# Details

[← Back to README](../README.md)

- [Real GitHub demo](#real-github-demo-github-demosh) (`github-demo.sh`)
- [Local repro](#local-repro-reprosh) (`repro.sh`)
- [Takeaways](#takeaways)

Both run in the [repro workflow](../.github/workflows/repro.yml): the local repro on every push and pull request,
the real GitHub demo only when started by hand (Actions → **repro** → **Run workflow**, tick the demo option).

## Real GitHub demo (`github-demo.sh`)

The real use case: *"I accidentally pushed a secret, cleaned it out of the history with `git filter-repo`,
and every commit got a new SHA. Is it gone?"*

### What it does

[`github-demo.sh`](../github-demo.sh) runs on this repository:

1. Builds a small project history on the branch [`demo-leaked-secret`](https://github.com/un4ckn0wl3z/git-history-repro/commits/demo-leaked-secret)
   and pushes it. The branch is an orphan branch standing in for a project's `main`; this repo's own `main` is never touched.
   `Initial commit` → `Add database config` (**commits `config/.env` with a fake password**) →
   `Add /users endpoint` → `Add setup steps to README`
2. Tries the naive fix: deletes `config/.env` in a new commit. The file is still in the history.
3. Does the proper fix: `git filter-repo --invert-paths --path config/.env`, then force push. The branch is kept,
   and the console prints the old and new SHA of every commit.
4. Opens the **old** SHAs on GitHub without credentials, like any visitor: the commit page, `.patch`,
   `blob/<old sha>/config/.env` (also at a later old commit), `raw.githubusercontent.com`, the zip, the REST API,
   and `git fetch <old sha>` into an empty repo. **All of them still show the password.**
5. Checks the repository itself: `config/.env` on the branch is 404, the branch's commit list contains none
   of the old SHAs, and a fresh `git clone` has no commit that touches `config/.env`.

### How results are judged

Every URL is printed in the console with its result, so you can click it yourself.
The job's Summary has the same list and the old → new SHA table with links.

| Result | Meaning |
|---|---|
| `[VISIBLE]` | HTTP 200 and, for pages that show file content, the fake password is actually in the response |
| `[NOT_VISIBLE]` | HTTP 404 |
| `[ERROR]` | Any other status (403, 429, 5xx). Always fails the job, so a rate limit can never look like a pass |

The job fails if any check does not match what the demo expects.

### Example: old commits you can open right now

From demo run [47077205121](https://github.com/un4ckn0wl3z/git-history-repro/actions/runs/47077205121).
`git filter-repo` removed `config/.env` and gave every commit from the leak onward a new SHA:

| Commit | Old SHA (no branch has it, still on GitHub) | New SHA (after filter-repo) |
|---|---|---|
| Initial commit | [`02dccec`](https://github.com/un4ckn0wl3z/git-history-repro/commit/02dcceca783404cc491833da2743c75be91a70a2) | [`02dccec`](https://github.com/un4ckn0wl3z/git-history-repro/commit/02dcceca783404cc491833da2743c75be91a70a2) (unchanged: before the leak) |
| Add database config | [`9940c00`](https://github.com/un4ckn0wl3z/git-history-repro/commit/9940c00ab134cadccf7265e6749b64adc8051189) **← the leak** | [`474005e`](https://github.com/un4ckn0wl3z/git-history-repro/commit/474005e540afcf3b2f79aedf4c25bb36c95e58e2) |
| Add /users endpoint | [`c6f2298`](https://github.com/un4ckn0wl3z/git-history-repro/commit/c6f229868b45b8ce8b041863b57e759872ddfc4e) | [`ce74e5a`](https://github.com/un4ckn0wl3z/git-history-repro/commit/ce74e5a5a1576420bb485276cca98107927431ed) |
| Add setup steps to README | [`832ea96`](https://github.com/un4ckn0wl3z/git-history-repro/commit/832ea964b829639703d854eba25c2421b5b09f50) | [`f912d44`](https://github.com/un4ckn0wl3z/git-history-repro/commit/f912d44f12eb1802504c8de4a2f7c03523cbd722) |
| Remove .env from repo, add .env.example | [`3634f0d`](https://github.com/un4ckn0wl3z/git-history-repro/commit/3634f0d4d203620ffc1c1ce20bb1cbccf5c78a8b) | [`23d1903`](https://github.com/un4ckn0wl3z/git-history-repro/commit/23d19035873e0e3ed9a24c543f674ca3639de786) |

`Initial commit` keeps its SHA because it comes before the leak: its content did not change.

Open an old SHA and the fake password is still there, with no login and no clone:

- the leak commit, with the password in the diff:
  <https://github.com/un4ckn0wl3z/git-history-repro/commit/9940c00ab134cadccf7265e6749b64adc8051189>
- `config/.env` at the leak commit:
  <https://github.com/un4ckn0wl3z/git-history-repro/blob/9940c00ab134cadccf7265e6749b64adc8051189/config/.env>
- `config/.env` at a later commit, which was also rewritten:
  <https://github.com/un4ckn0wl3z/git-history-repro/blob/832ea964b829639703d854eba25c2421b5b09f50/config/.env>
- the raw file:
  <https://raw.githubusercontent.com/un4ckn0wl3z/git-history-repro/9940c00ab134cadccf7265e6749b64adc8051189/config/.env>
- or with Git, into an empty repo:

  ```bash
  git init leak && cd leak
  ```

  ```bash
  git fetch https://github.com/un4ckn0wl3z/git-history-repro 9940c00ab134cadccf7265e6749b64adc8051189
  ```

  ```bash
  git show FETCH_HEAD:config/.env
  ```

Opening an old commit, GitHub shows a banner saying it does not belong to any branch of this repository.

### The `github-docs` job: GitHub's own steps

The second job runs the same story on the branch
[`demo-leaked-secret-github`](https://github.com/un4ckn0wl3z/git-history-repro/commits/demo-leaked-secret-github),
but removes the secret by following GitHub's
[Removing sensitive data from a repository](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/removing-sensitive-data-from-a-repository):

1. clone the repository
2. `git-filter-repo --sensitive-data-removal --invert-paths --path config/.env`
3. check that the file is gone from every commit
4. count affected pull requests: `grep -c '^refs/pull/.*/head$' .git/filter-repo/changed-refs`
5. force push

The log also shows what `--sensitive-data-removal` adds: the **First Changed Commit(s)**
(the SHA GitHub asks you to send to Support) and filter-repo's "next steps" list.
The result is the same as the other job: the old SHAs still show the password.

Two deliberate differences from the docs, both to keep this repo's real `main` untouched:

| Docs | This demo | Why |
|---|---|---|
| `git clone` (every branch) and `--sensitive-data-removal` fetches every ref | `git clone --single-branch` and `--no-fetch` | Otherwise `main` is rewritten too |
| `git push --force --mirror origin` | `git push --force origin demo-leaked-secret-github` | Otherwise `main` is force pushed |

Why `main` would change at all, when it never contained `config/.env`: every commit on `main` is signed
(GitHub shows **Verified**), and `git filter-repo` drops commit signatures when it rewrites. Tested locally with the docs'
exact command, all 14 commits on `main` got new SHAs with identical trees. On a real project with signed commits,
expect every signed commit to be rewritten, not only the ones after the leak.

### Notes

- Every run recreates `demo-leaked-secret`, so after the next run the "new SHA" column above is no longer on the branch
  either. Those commits stay viewable by SHA too.
- Each run **intentionally leaves unreachable commits with a fake password in this repository**. Only GitHub Support
  can remove them.
- If you fork this repo, the demo runs against your fork.

## Local repro (`repro.sh`)

Shows the same thing without GitHub: a local bare repo plays the server, so no network or account is needed.
Every Git host (GitHub, GitLab, Bitbucket, Gitea) stores repositories on disk as bare repos just like this one.
It also covers what the GitHub demo cannot: PR refs, fetch protocols, and what `gc` on the server does.

### Requirements

- Git 2.26 or newer (tested with 2.43)
- [git-filter-repo](https://github.com/newren/git-filter-repo)

```bash
pip install git-filter-repo
```

(or `brew install git-filter-repo` / `apt install git-filter-repo`)

### Running it

```bash
./repro.sh
```

The script builds everything in a `work/` directory, which is deleted and recreated on every run.
It does not touch your Git configuration, because it sets `GIT_CONFIG_GLOBAL=/dev/null`.
To build somewhere else, pass a path, e.g. `./repro.sh /tmp/repro`.

Every check states the result it expects. If any result differs (for example a future Git version changes its behavior),
the script prints `UNEXPECTED` and exits with status 1.

### Steps

| Step | Action | Result |
|---|---|---|
| 0 | Create `server.git` (bare). Alice commits `secret.txt` and pushes. Bob clones. A `refs/pull/1/head` ref is created pointing at the secret commit to simulate a PR. | |
| 1 | Alice removes the secret commit with `rebase --onto`, then `push --force`. | `main` no longer contains `secret.txt`, **but the commit and blob are still on the server**, and in Bob's clone. |
| 2 | Do it by the book: fresh clone, run `git filter-repo --invert-paths --path secret.txt`, then force push. | The new history has no `secret.txt` anywhere, **but the old objects are still on the server**, and `refs/pull/1/head` still points at the secret commit. |
| 3a | An outsider who never cloned the repo fetches `refs/pull/1/head`. | They get the secret. PR refs are created by the server, so the repo owner cannot force push over them. |
| 3b | Delete the PR ref so nothing points at the secret commit (it is dangling), then have the outsider fetch it by SHA. | Protocol v0: **refused**. Protocol v2 (the default): **fetched**. |
| 4 | Run `git gc` and `git gc --prune=now` on the server. | **Still there after both**, because the server's reflog still references it (and plain `gc` also has a 2-week grace period). |
| 5 | Run `git reflog expire --expire=now --all && git gc --prune=now` on the server. | Gone from the server and can no longer be fetched by SHA, **but still present in Bob's clone and in Alice's local repo**. |

Every command is printed as `$ command` before it runs, followed by its real output.
Long values are shown as the shell variables that hold them (`"$SERVER"`, `"$SECRET_COMMIT"`, `"$SECRET_BLOB"`),
so you can copy the commands and replay the whole session by hand, in order, starting with the **Setup** lines.

Sample output (excerpt):

```
== 2. Method 2: git filter-repo removes secret.txt from every commit, then force push ==
   ...
   # no commit in main touches secret.txt any more (no output):
   $ git -C server.git log --oneline main -- secret.txt

   $ git -C server.git cat-file -e "$SECRET_COMMIT" && echo present || echo gone
     present
   [PRESENT] original secret commit on the server

== 3. Can an outsider who never cloned fetch the secret commit? ==
   ...
   # old protocol v0: what you ask for must be an advertised ref
   $ git init -q outsider
   $ git -C outsider -c protocol.version=0 fetch -q "$SERVER" "$SECRET_COMMIT"
     error: Server does not allow request for unadvertised object d627e5826d13582fceb840896cd1bd5c619fc47e
   [REFUSED] protocol v0: the server refused it

   # protocol v2 (the default since Git 2.26)
   $ git -C outsider -c protocol.version=2 fetch -q "$SERVER" "$SECRET_COMMIT"
   $ git -C outsider show FETCH_HEAD:secret.txt
     AWS_SECRET=hunter2-DO-NOT-LEAK
   [FETCHED] protocol v2: an outsider fetched it
```

SHAs change on every run, because commits include the current time.

### Exploring by hand

After running the script you can poke around in `work/`, for example:

```bash
cd work
```

Find the SHA of the secret commit from Bob's clone:

```bash
SHA=$(git -C bob log --format=%H -1 -- secret.txt); echo $SHA
```

Read the secret from Bob's clone (the server has been cleaned by now, but Bob still has it):

```bash
git -C bob show $SHA:secret.txt
```

List objects in Alice's repo that no ref points to:

```bash
git -C alice fsck --unreachable --no-reflogs
```

To inspect a particular step in detail, replay the printed commands by hand up to that step,
then look around with `git -C server.git for-each-ref`, `git -C server.git reflog show main`
or `git -C server.git cat-file -p "$SECRET_COMMIT"`.

## Takeaways

1. **Force push deletes nothing.** It only moves a branch to a different commit.
   Every old object is still in the server's object database.
2. **filter-repo only works on your local copy.** It produces a clean new history, but pushing it just adds new objects and moves refs.
   It does not tell the server to delete the old objects.
3. **Refs created by the server**, such as `refs/pull/*` (GitHub, Gitea) and `refs/merge-requests/*` (GitLab),
   keep the secret commit reachable, so `gc` cannot remove it and the repo owner cannot push over them.
4. **No ref is needed to fetch it.** Until the server runs gc, a client using protocol v2 (the default since Git 2.26)
   can fetch a dangling commit just by knowing its SHA, even without `uploadpack.allowAnySHA1InWant` enabled on the server.
   Only protocol v0 checks that the requested object is an advertised ref. (Observed with Git 2.43.)
   GitHub serves old commits by SHA too, as the demo shows.
5. **Plain `gc` is not enough.** The server's reflog still references the objects, and unreferenced objects are kept for another 2 weeks.
   You have to expire the reflog and run `gc --prune=now` on the server, which users of hosted services cannot do themselves
   (GitHub and Bitbucket require a Support request; GitLab has the Remove blobs feature).
6. **Clones that others already pulled can never be cleaned.** Even after the server is clean, Bob can still read the secret.
   Forks, mirrors, and CI caches are the same.

**Bottom line:** treat any secret that has been pushed as leaked. Rotate it first, always. Rewriting history is only cleanup afterwards.
