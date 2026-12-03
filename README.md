# repro: deleting commits or running filter-repo and force pushing does not remove data from the server

This repro shows that rewriting history locally and force pushing only moves a branch.
The original commit and the secret file are still on the server, can still be fetched, and still exist in other people's clones.

It uses a local bare repo as the server, so no network access or GitHub account is needed.
Every Git host (GitHub, GitLab, Bitbucket, Gitea) stores repositories on disk as bare repos just like this one.

## Requirements

- Git 2.26 or newer (tested with 2.43)
- [git-filter-repo](https://github.com/newren/git-filter-repo)

```bash
pip install git-filter-repo
```

(or `brew install git-filter-repo` / `apt install git-filter-repo`)

## Running it

```bash
./repro.sh
```

The script builds everything in a `work/` directory, which is deleted and recreated on every run.
It does not touch your Git configuration, because it sets `GIT_CONFIG_GLOBAL=/dev/null`.
To build somewhere else, pass a path, e.g. `./repro.sh /tmp/repro`.

The script's output messages are in Thai; the steps and results are described in English below.

## What the script does

| Step | Action | Result |
|---|---|---|
| 0 | Create `server.git` (bare). Alice commits `secret.txt` and pushes. Bob clones. A `refs/pull/1/head` ref is created pointing at the secret commit to simulate a PR. | |
| 1 | Alice removes the secret commit with `rebase --onto`, then `push --force`. | `main` no longer contains `secret.txt`, **but the commit and blob are still on the server**, and in Bob's clone. |
| 2 | Do it by the book: fresh clone, run `git filter-repo --invert-paths --path secret.txt`, then force push. | The new history has no `secret.txt` anywhere, **but the old objects are still on the server**, and `refs/pull/1/head` still points at the secret commit. |
| 3a | An outsider who never cloned the repo fetches `refs/pull/1/head`. | They get the secret. PR refs are created by the server, so the repo owner cannot force push over them. |
| 3b | Delete the PR ref so nothing points at the secret commit (it is dangling), then have the outsider fetch it by SHA. | Protocol v0: **refused**. Protocol v2 (the default): **fetched**. |
| 4 | Run `git gc` and `git gc --prune=now` on the server. | **Still there after both**, because the server's reflog still references it (and plain `gc` also has a 2-week grace period). |
| 5 | Run `git reflog expire --expire=now --all && git gc --prune=now` on the server. | Gone from the server and can no longer be fetched by SHA, **but still present in Bob's clone and in Alice's local repo**. |

Sample output (excerpt, messages are in Thai: `[ยังอยู่]` = still present, `[หายแล้ว]` = gone, `[ดึงได้]` = fetched, `[ดึงไม่ได้]` = refused):

```
== 2. วิธีที่ 2: git filter-repo ลบ secret.txt ออกจากทุก commit แล้ว force push ==
   มี commit ไหนใน main ที่ยังมี secret.txt: 0 commit

   [ยังอยู่] commit ลับเดิม ยังอยู่บน server
   [ยังอยู่] blob secret.txt ยังอยู่บน server
   refs/pull/1/head ยังชี้ที่: 0aef3cd  (= commit ลับ)

== 3. คนนอกที่ไม่เคย clone ดึง commit ลับด้วย SHA ได้ไหม ==
   [ดึงไม่ได้] protocol v0: คนนอก fetch 0aef3cd ด้วย SHA ไม่ได้
   [ดึงได้] protocol v2: คนนอก fetch 0aef3cd ด้วย SHA ได้ ได้เนื้อหา: AWS_SECRET=hunter2-DO-NOT-LEAK

== 5. สิ่งเดียวที่ลบได้จริง: expire reflog + gc --prune=now ฝั่ง server ==
   [หายแล้ว] blob secret.txt บน server
   [ยังอยู่] แต่ใน clone ของ bob (ไม่มีใครตามไปลบให้ได้)
```

SHAs change on every run, because commits include the current time.

## Exploring by hand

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

To inspect a particular step in detail, add an `exit` at that point in `repro.sh` and rerun it.
Then inspect the server with `git -C work/server.git cat-file -p <sha>`, `git -C work/server.git for-each-ref`,
or `git -C work/server.git reflog show main`.

## Takeaways

1. **Force push deletes nothing.** It only moves `refs/heads/main` to a different commit.
   Every old object is still in the server's object database.
2. **filter-repo only works on your local copy.** It produces a clean new history, but pushing it just adds new objects and moves refs.
   It does not tell the server to delete the old objects.
3. **Refs created by the server**, such as `refs/pull/*` (GitHub, Gitea) and `refs/merge-requests/*` (GitLab),
   keep the secret commit reachable, so `gc` cannot remove it and the repo owner cannot push over them.
4. **No ref is needed to fetch it.** Until the server runs gc, a client using protocol v2 (the default since Git 2.26)
   can fetch a dangling commit just by knowing its SHA, even without `uploadpack.allowAnySHA1InWant` enabled on the server.
   Only protocol v0 checks that the requested object is an advertised ref. (Observed with Git 2.43.)
5. **Plain `gc` is not enough.** The server's reflog still references the objects, and unreferenced objects are kept for another 2 weeks.
   You have to expire the reflog and run `gc --prune=now` on the server, which users of hosted services cannot do themselves
   (GitHub and Bitbucket require a Support request; GitLab has the Remove blobs feature).
6. **Clones that others already pulled can never be cleaned.** Even after the server is clean, Bob can still read the secret.
   Forks, mirrors, and CI caches are the same.

**Bottom line:** treat any secret that has been pushed as leaked. Rotate it first, always. Rewriting history is only cleanup afterwards.

## Trying it on real GitHub (optional)

Use a throwaway repo and fake values only. Never use a real secret.

1. Create a new repo on GitHub, push a commit containing a fake file such as `secret.txt`, and note its SHA.
2. Remove that commit with `git reset --hard HEAD~1`, then `git push --force`.
3. Open `https://github.com/<owner>/<repo>/commit/<SHA>`: the commit is still visible
   (GitHub shows a banner saying the commit does not belong to any branch of the repository).
4. If you opened a PR from that commit, `git fetch origin pull/<N>/head` still brings the original commit back.
