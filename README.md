# git-history-repro

[![repro](https://github.com/un4ckn0wl3z/git-history-repro/actions/workflows/repro.yml/badge.svg)](https://github.com/un4ckn0wl3z/git-history-repro/actions/workflows/repro.yml)

Proof that removing a pushed secret with `git filter-repo` + force push does **not** remove it from GitHub.
Every commit gets a new SHA, but anyone who knows an old SHA can still read the file.

**Pushed a secret? Rotate it first.** Rewriting history is only cleanup.

## Run it

**On GitHub (no clone needed)**

1. Go to [Actions → repro](https://github.com/un4ckn0wl3z/git-history-repro/actions/workflows/repro.yml)
2. Click **Run workflow**, tick **"Also run the real use case on GitHub"**, click **Run workflow**

The demo pushes a fake password in `config/.env`, removes it with `git filter-repo`, and force pushes. It runs twice:

| Job | Branch | How the secret is removed |
|---|---|---|
| `filter-repo` | `demo-leaked-secret` | `git filter-repo --refs <branch> --invert-paths --path config/.env` |
| `github-docs` | `demo-leaked-secret-github` | the steps from [GitHub's docs](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/removing-sensitive-data-from-a-repository): fresh clone, `git-filter-repo --sensitive-data-removal`, check affected PRs, force push |

**Locally (simulated server, no network)**

```bash
pip install git-filter-repo
```

```bash
./repro.sh
```

## See the results

1. Open the run, then the **Real GitHub demo** job
2. Read the console, or the run's **Summary**:
   - old SHA → new SHA for every commit
   - `[VISIBLE]`: URLs using the **old** SHAs that still show the password
   - `[NOT_VISIBLE]`: the branch, its commit list and a fresh clone, where it is gone
3. Click any `[VISIBLE]` URL to see it yourself

The job fails if any result is not what the demo expects.

## Example you can open now

**`filter-repo` job**, from [run 47077205121](https://github.com/un4ckn0wl3z/git-history-repro/actions/runs/47077205121):

| Commit | Old SHA (still on GitHub) | New SHA |
|---|---|---|
| Add database config **← leak** | [`9940c00`](https://github.com/un4ckn0wl3z/git-history-repro/commit/9940c00ab134cadccf7265e6749b64adc8051189) | [`474005e`](https://github.com/un4ckn0wl3z/git-history-repro/commit/474005e540afcf3b2f79aedf4c25bb36c95e58e2) |
| Add /users endpoint | [`c6f2298`](https://github.com/un4ckn0wl3z/git-history-repro/commit/c6f229868b45b8ce8b041863b57e759872ddfc4e) | [`ce74e5a`](https://github.com/un4ckn0wl3z/git-history-repro/commit/ce74e5a5a1576420bb485276cca98107927431ed) |
| Add setup steps to README | [`832ea96`](https://github.com/un4ckn0wl3z/git-history-repro/commit/832ea964b829639703d854eba25c2421b5b09f50) | [`f912d44`](https://github.com/un4ckn0wl3z/git-history-repro/commit/f912d44f12eb1802504c8de4a2f7c03523cbd722) |

The password is still here: [config/.env at the old SHA](https://github.com/un4ckn0wl3z/git-history-repro/blob/9940c00ab134cadccf7265e6749b64adc8051189/config/.env)

**`github-docs` job** (GitHub's own steps, `git-filter-repo --sensitive-data-removal`),
from [run 47083539182](https://github.com/un4ckn0wl3z/git-history-repro/actions/runs/47083539182):

| Commit | Old SHA (still on GitHub) | New SHA |
|---|---|---|
| Add database config **← leak** | [`dc18a5d`](https://github.com/un4ckn0wl3z/git-history-repro/commit/dc18a5de74da9334a04b2e383c70f07032bc5c02) | [`f4b0bad`](https://github.com/un4ckn0wl3z/git-history-repro/commit/f4b0badc40f8fd5eb7de33e5f77324e2332d238a) |
| Add /users endpoint | [`c428524`](https://github.com/un4ckn0wl3z/git-history-repro/commit/c4285243a26e32e81a385c55f3bd60523613538a) | [`4ab63c2`](https://github.com/un4ckn0wl3z/git-history-repro/commit/4ab63c2cafcc9a5b15b47598b45cb48d44a2af81) |
| Add setup steps to README | [`8e18cd3`](https://github.com/un4ckn0wl3z/git-history-repro/commit/8e18cd3c47d4892e84ddf5d625a2624f35f6e086) | [`d990877`](https://github.com/un4ckn0wl3z/git-history-repro/commit/d990877e7ec38ab519a26b5847e101139448eea4) |

The password is still here: [config/.env at the old SHA](https://github.com/un4ckn0wl3z/git-history-repro/blob/dc18a5de74da9334a04b2e383c70f07032bc5c02/config/.env)
(`dc18a5d` is also the **First Changed Commit** that `--sensitive-data-removal` reported, the SHA GitHub asks you to send to Support)

> Each demo run leaves commits with a **fake** password in this repo on purpose. Only GitHub Support can remove them.

## Dangling Commit Finder (web tool)

A static page in [`pages/`](pages/index.html): paste a repo, pick a branch, and it lists every commit GitHub
still serves — including the dangling ones a history rewrite left behind — and lets you search them for secrets
(e.g. `password`), showing the matching diff line. It runs entirely in your browser against the public GitHub API.

**Enable it once** (I can't flip this setting from a script): repo **Settings → Pages → Build and deployment →
Source → GitHub Actions**. Then the [`pages` workflow](.github/workflows/pages.yml) deploys it to
`https://un4ckn0wl3z.github.io/git-history-repro/` on every push to `pages/` (or run it by hand from the Actions tab).

> Only scan repositories you own or are authorized to test.

More: what each script does, all old commit links, and why it happens → [docs/details.md](docs/details.md)
