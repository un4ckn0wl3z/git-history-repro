#!/usr/bin/env bash
# Proves that "delete a commit and force push" or "git filter-repo and force push"
# does NOT remove the commit / secret file from the server.
#
# A local bare repo stands in for the server (Git hosts store repos the same way),
# so no network access or GitHub account is needed.
set -euo pipefail

# ---------- make results identical on every machine ----------
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=alice GIT_AUTHOR_EMAIL=alice@example.com
export GIT_COMMITTER_NAME=alice GIT_COMMITTER_EMAIL=alice@example.com
export GIT_ADVICE=0

command -v git-filter-repo >/dev/null || {
  echo "git-filter-repo is required:  pip install git-filter-repo  (or brew/apt install git-filter-repo)"
  exit 1
}

WORK="${1:-$(cd "$(dirname "$0")" && pwd)/work}"
rm -rf "$WORK"; mkdir -p "$WORK"; cd "$WORK"
URL="file://$WORK/server.git"   # file:// forces the real wire protocol (upload-pack), like a remote

hr()    { printf '\n\033[1;36m== %s ==\033[0m\n' "$*"; }
say()   { printf '   %s\n' "$*"; }
# check <repo> <object> <label>: report whether the object still exists in that repo
check() {
  if git -C "$1" cat-file -e "$2" 2>/dev/null; then
    printf '   \033[1;31m[PRESENT]\033[0m %s\n' "$3"
  else
    printf '   \033[1;32m[GONE]\033[0m %s\n' "$3"
  fi
}
# can_fetch <sha> [protocol]: an "outsider" who never cloned tries to fetch the commit by SHA
can_fetch() {
  local proto="${2:-2}"
  rm -rf outsider; git init -q outsider
  if git -C outsider -c protocol.version="$proto" fetch -q "$URL" "$1" 2>/dev/null; then
    printf '   \033[1;31m[FETCHED]\033[0m protocol v%s: outsider fetched %s by SHA, got: %s\n' \
      "$proto" "${1:0:7}" "$(git -C outsider show FETCH_HEAD:secret.txt 2>/dev/null || echo '-')"
  else
    printf '   \033[1;32m[REFUSED]\033[0m protocol v%s: outsider could not fetch %s by SHA\n' "$proto" "${1:0:7}"
  fi
}

# ======================================================================
hr "0. Create the server and push a secret to it"
git init -q --bare -b main server.git
# Real Git hosts keep reflogs on the server (GitHub/GitLab/Bitbucket all do). Simulate that:
git -C server.git config core.logAllRefUpdates always

git clone -q "$URL" alice 2>/dev/null
cd alice
echo "# demo" > README.md;              git add . && git commit -qm "initial"
echo "AWS_SECRET=hunter2-DO-NOT-LEAK" > secret.txt
git add . && git commit -qm "add config (oops, secret)"
echo "more work" >> README.md;         git add . && git commit -qm "more work"
git push -q origin main
cd ..

SECRET_COMMIT=$(git -C alice rev-parse HEAD~1)
SECRET_BLOB=$(git -C alice rev-parse HEAD~1:secret.txt)
say "secret commit       : $SECRET_COMMIT"
say "secret.txt blob     : $SECRET_BLOB"

# Bob clones before Alice notices (same as a fork / mirror / CI cache)
git clone -q "$URL" bob 2>/dev/null
# Simulate a PR: GitHub/GitLab/Gitea create a server-side ref when a PR is opened
# (refs/pull/N/head, refs/merge-requests/N/head), which the owner cannot force push over
git -C alice push -q origin "$SECRET_COMMIT:refs/pull/1/head"
say "Bob has cloned, and PR #1 points at the secret commit"

# ======================================================================
hr "1. Method 1: drop the commit with rebase, then force push"
cd alice
git rebase -q --onto HEAD~2 HEAD~1      # cut out the secret commit
git push -q --force origin main
cd ..
say "main on the server now:"
git -C server.git log --oneline main | sed 's/^/     /'
say "secret.txt in main: $(git -C server.git cat-file -e main:secret.txt 2>/dev/null && echo yes || echo no)"
echo
check server.git "$SECRET_COMMIT" "secret commit on the server"
check server.git "$SECRET_BLOB"   "secret.txt blob on the server"
say "content read from the server by SHA: $(git -C server.git cat-file -p "$SECRET_BLOB")"
check bob "$SECRET_COMMIT" "secret commit in Bob's clone"

# ======================================================================
hr "2. Method 2: git filter-repo removes secret.txt from every commit, then force push"
# Done by the book: fresh clone (filter-repo wants one), run it, push over the remote.
# Put the secret commit back on main first so filter-repo has something to remove.
git -C server.git update-ref refs/heads/main "$SECRET_COMMIT"
git clone -q "$URL" alice2 2>/dev/null
cd alice2
git filter-repo --quiet --force --invert-paths --path secret.txt
git remote add origin "$URL"                       # filter-repo removes the remote as a safety measure
git push -q --force origin main
cd ..
say "main after filter-repo:"
git -C server.git log --oneline main | sed 's/^/     /'
say "commits in main that still contain secret.txt: $(git -C server.git log --oneline main -- secret.txt | wc -l | tr -d ' ')"
echo
check server.git "$SECRET_COMMIT" "original secret commit on the server"
check server.git "$SECRET_BLOB"   "secret.txt blob on the server"
say "refs/pull/1/head still points at: $(git -C server.git rev-parse --short refs/pull/1/head)  (= the secret commit)"

# ======================================================================
hr "3. Can an outsider who never cloned fetch the secret commit?"
say "3a) Through the PR ref that is still there:"
rm -rf outsider; git init -q outsider
git -C outsider fetch -q "$URL" refs/pull/1/head
say "   fetched refs/pull/1/head -> secret.txt = $(git -C outsider show FETCH_HEAD:secret.txt)"

say "3b) Delete the PR ref so nothing points at the secret commit (dangling), then fetch by SHA:"
git -C server.git update-ref -d refs/pull/1/head
say "   (plain Git server, all defaults, uploadpack.allowAnySHA1InWant NOT enabled)"
can_fetch "$SECRET_COMMIT" 0   # old protocol: wants must be advertised refs
can_fetch "$SECRET_COMMIT" 2   # protocol v2 (default since Git 2.26)
say "   => with today's default protocol v2, knowing the SHA is enough to fetch any object not yet gc'd"

# ======================================================================
hr "4. Does a normal gc on the server remove it?"
git -C server.git gc -q
check server.git "$SECRET_BLOB" "after plain 'git gc' (unreachable objects are kept 2 more weeks, gc.pruneExpire)"
git -C server.git gc -q --prune=now
check server.git "$SECRET_BLOB" "after 'git gc --prune=now' (the server's reflog still references it)"
say "the server's reflog for main still remembers the secret commit:"
git -C server.git reflog show main | grep -F "${SECRET_COMMIT:0:7}" | sed 's/^/     /' || true

# ======================================================================
hr "5. The only real removal: expire the reflog + gc --prune=now on the server"
say "(on a real host this is what GitHub/Bitbucket Support does, or GitLab 'Remove blobs')"
git -C server.git reflog expire --expire=now --all
git -C server.git gc -q --prune=now
check server.git "$SECRET_COMMIT" "secret commit on the server"
check server.git "$SECRET_BLOB"   "secret.txt blob on the server"
can_fetch "$SECRET_COMMIT" 2
echo
check bob   "$SECRET_BLOB" "but in Bob's clone (nobody can clean that up)"
check alice "$SECRET_BLOB" "and in Alice's own original repo (local reflog)"
say "Bob can still read: $(git -C bob show "$SECRET_COMMIT":secret.txt)"

hr "Summary"
cat <<'EOF'
   - rebase/reset + force push : only moves the branch; old objects stay on the server
   - filter-repo + force push  : rewrites history, but old objects stay on the server
   - server-created refs (PR/MR) cannot be force pushed over and keep objects reachable
   - plain git gc removes nothing (grace period + reflog); the server must expire reflog + gc --prune=now
   - clones/forks/mirrors others already pulled can never be cleaned  =>  always rotate the secret first
EOF
