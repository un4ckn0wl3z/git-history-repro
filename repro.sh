#!/usr/bin/env bash
# Proves that "delete a commit and force push" or "git filter-repo and force push"
# does NOT remove the commit / secret file from the server.
#
# A local bare repo stands in for the server (Git hosts store repos the same way),
# so no network access or GitHub account is needed.
#
# Every command is printed as "$ command" before it runs, followed by its real output.
# Long values are shown as the shell variables that hold them ("$SERVER", "$SECRET_COMMIT",
# "$SECRET_BLOB"), so the printed commands can be copied and replayed by hand in order,
# starting with the Setup lines.
set -euo pipefail

command -v git-filter-repo >/dev/null || {
  echo "git-filter-repo is required:  pip install git-filter-repo  (or brew/apt install git-filter-repo)"
  exit 1
}

WORK="${1:-$(cd "$(dirname "$0")" && pwd)/work}"
rm -rf "$WORK"; mkdir -p "$WORK"; cd "$WORK"
SERVER="file://$WORK/server.git"   # file:// forces the real wire protocol (upload-pack), like a remote

hr()   { printf '\n\033[1;36m== %s ==\033[0m\n' "$*"; }
say()  { printf '   %s\n' "$*"; }
# q <args...>: quote arguments the way you would type them in a shell
q() {
  local a out=""
  for a in "$@"; do
    if [[ "$a" =~ ^[A-Za-z0-9_./:@%=+,~^-]+$ ]]; then out+="$a "; else out+="'${a//\'/\'\\\'\'}' "; fi
  done
  out="${out% }"
  # show the long values as the shell variables that hold them, so the commands can be replayed
  out="${out//$SERVER/\"\$SERVER\"}"
  [ -n "${SECRET_COMMIT:-}" ] && out="${out//$SECRET_COMMIT/\"\$SECRET_COMMIT\"}"
  [ -n "${SECRET_BLOB:-}" ]   && out="${out//$SECRET_BLOB/\"\$SECRET_BLOB\"}"
  printf '%s' "$out"
}
show() { printf '   \033[1;34m$ %s\033[0m\n' "$*"; }
out()  { sed 's/^/     /'; }
run()  { show "$(q "$@")"; "$@" 2>&1 | out; return "${PIPESTATUS[0]}"; }
# put '>'|'>>' <file>, content on stdin: write the file and show it as the heredoc you would type
put() {
  local op="$1" f="$2" content
  content=$(cat)
  show "cat $op $f <<'EOF'"
  printf '%s\nEOF\n' "$content" | out
  if [ "$op" = '>' ]; then printf '%s\n' "$content" > "$f"; else printf '%s\n' "$content" >> "$f"; fi
}

# Every check states the result this repro expects. A mismatch is reported and makes
# the script exit non-zero, so CI fails if Git ever behaves differently.
CHECKS=0; MISMATCHES=0
expect() {  # expect <expected> <actual>
  CHECKS=$((CHECKS + 1))
  if [ "$1" != "$2" ]; then
    MISMATCHES=$((MISMATCHES + 1))
    printf '   \033[1;33m^ UNEXPECTED: expected %s\033[0m\n' "$1"
  fi
}
# check <repo> <object> <PRESENT|GONE> <label>: does the object still exist in that repo?
check() {
  local got=GONE color=32
  show "$(q git -C "$1" cat-file -e "$2") && echo present || echo gone"
  if git -C "$1" cat-file -e "$2" 2>/dev/null; then got=PRESENT color=31; fi
  [ "$got" = PRESENT ] && echo present | out || echo gone | out
  printf '   \033[1;%sm[%s]\033[0m %s\n\n' "$color" "$got" "$4"
  expect "$3" "$got"
}
# can_fetch <sha-or-ref> <protocol> <FETCHED|REFUSED>: an "outsider" who never cloned
# tries to fetch it directly from the server
can_fetch() {
  local what="$1" proto="$2" got=REFUSED
  run rm -rf outsider
  run git init -q outsider
  if run git -C outsider -c protocol.version="$proto" fetch -q "$SERVER" "$what"; then
    got=FETCHED
    run git -C outsider show FETCH_HEAD:secret.txt
    printf '   \033[1;31m[FETCHED]\033[0m protocol v%s: an outsider fetched it\n\n' "$proto"
  else
    printf '   \033[1;32m[REFUSED]\033[0m protocol v%s: the server refused it\n\n' "$proto"
  fi
  expect "$3" "$got"
}

# ======================================================================
hr "Setup (run these first if you want to replay the commands by hand)"
show "mkdir work && cd work"
show "SERVER=file://\$PWD/server.git"
say "# use a clean Git config and fixed names, so the result is the same on every machine"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ADVICE=0
export GIT_AUTHOR_NAME=alice GIT_AUTHOR_EMAIL=alice@example.com
export GIT_COMMITTER_NAME=alice GIT_COMMITTER_EMAIL=alice@example.com
show "export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ADVICE=0"
show "export GIT_AUTHOR_NAME=alice GIT_AUTHOR_EMAIL=alice@example.com"
show "export GIT_COMMITTER_NAME=alice GIT_COMMITTER_EMAIL=alice@example.com"

# ======================================================================
hr "0. Create the server and push a secret to it"
run git init -q --bare -b main server.git
say "# real Git hosts keep reflogs on the server (GitHub/GitLab/Bitbucket all do); simulate that"
run git -C server.git config core.logAllRefUpdates always

run git clone -q "$SERVER" alice
put '>' alice/README.md <<'EOF'
# demo
EOF
run git -C alice add -A
run git -C alice commit -qm "initial"
put '>' alice/secret.txt <<'EOF'
AWS_SECRET=hunter2-DO-NOT-LEAK
EOF
run git -C alice add -A
run git -C alice commit -qm "add config (oops, secret)"
put '>>' alice/README.md <<'EOF'
more work
EOF
run git -C alice add -A
run git -C alice commit -qm "more work"
run git -C alice push -q origin main
run git -C alice log --oneline

say ""
say "# remember the secret commit and the blob that holds secret.txt"
SECRET_COMMIT=$(git -C alice rev-parse HEAD~1)
SECRET_BLOB=$(git -C alice rev-parse HEAD~1:secret.txt)
show 'SECRET_COMMIT=$(git -C alice rev-parse HEAD~1)'
show 'SECRET_BLOB=$(git -C alice rev-parse HEAD~1:secret.txt)'
show 'echo "$SECRET_COMMIT $SECRET_BLOB"'
echo "$SECRET_COMMIT $SECRET_BLOB" | out

say ""
say "# Bob clones before Alice notices (same as a fork / mirror / CI cache)"
run git clone -q "$SERVER" bob
say "# simulate a PR: GitHub/GitLab/Gitea create a server-side ref when a PR is opened"
say "# (refs/pull/N/head, refs/merge-requests/N/head), which the owner cannot force push over"
run git -C alice push -q origin "$SECRET_COMMIT:refs/pull/1/head"
run git -C server.git for-each-ref

# ======================================================================
hr "1. Method 1: drop the commit with rebase, then force push"
say "# cut the secret commit (HEAD~1) out of the branch"
run git -C alice rebase -q --onto HEAD~2 HEAD~1
run git -C alice push -q --force origin main
run git -C server.git log --oneline main
show "git -C server.git cat-file -e main:secret.txt && echo yes || echo no"
IN_MAIN=$(git -C server.git cat-file -e main:secret.txt 2>/dev/null && echo yes || echo no)
echo "$IN_MAIN" | out
say "# secret.txt is no longer in main, but:"
expect no "$IN_MAIN"
echo
check server.git "$SECRET_COMMIT" PRESENT "secret commit on the server"
check server.git "$SECRET_BLOB"   PRESENT "secret.txt blob on the server"
run git -C server.git cat-file -p "$SECRET_BLOB"
echo
check bob "$SECRET_COMMIT" PRESENT "secret commit in Bob's clone"

# ======================================================================
hr "2. Method 2: git filter-repo removes secret.txt from every commit, then force push"
say "# put the secret commit back on main first, so filter-repo has something to remove"
run git -C server.git update-ref refs/heads/main "$SECRET_COMMIT"
say "# done by the book: a fresh clone (filter-repo wants one), rewrite, push over the remote"
run git clone -q "$SERVER" alice2
run git -C alice2 filter-repo --force --invert-paths --path secret.txt
say "# filter-repo removes the 'origin' remote as a safety measure; add it back"
run git -C alice2 remote add origin "$SERVER"
run git -C alice2 push -q --force origin main
run git -C server.git log --oneline main
say "# no commit in main touches secret.txt any more (no output):"
run git -C server.git log --oneline main -- secret.txt
IN_HISTORY=$(git -C server.git log --oneline main -- secret.txt | wc -l | tr -d ' ')
expect 0 "$IN_HISTORY"
echo
check server.git "$SECRET_COMMIT" PRESENT "original secret commit on the server"
check server.git "$SECRET_BLOB"   PRESENT "secret.txt blob on the server"
say "# and the PR ref still points at the secret commit:"
run git -C server.git rev-parse refs/pull/1/head

# ======================================================================
hr "3. Can an outsider who never cloned fetch the secret commit?"
say "# 3a) through the PR ref that is still there"
can_fetch refs/pull/1/head 2 FETCHED

say "# 3b) delete the PR ref so nothing points at the secret commit (dangling), then fetch by SHA"
run git -C server.git update-ref -d refs/pull/1/head
run git -C server.git for-each-ref
say "# plain Git server, all defaults, uploadpack.allowAnySHA1InWant NOT enabled"
say "# old protocol v0: what you ask for must be an advertised ref"
can_fetch "$SECRET_COMMIT" 0 REFUSED
say "# protocol v2 (the default since Git 2.26)"
can_fetch "$SECRET_COMMIT" 2 FETCHED
say "=> with today's default protocol v2, knowing the SHA is enough to fetch any object not yet gc'd"

# ======================================================================
hr "4. Does a normal gc on the server remove it?"
say "# plain gc keeps unreachable objects for 2 more weeks (gc.pruneExpire)"
run git -C server.git gc -q
check server.git "$SECRET_BLOB" PRESENT "after plain 'git gc'"
say "# prune now: still kept, because the server's reflog references it"
run git -C server.git gc -q --prune=now
check server.git "$SECRET_BLOB" PRESENT "after 'git gc --prune=now'"
run git -C server.git reflog show main

# ======================================================================
hr "5. The only real removal: expire the reflog + gc --prune=now on the server"
say "# on a real host this is what GitHub/Bitbucket Support does, or GitLab 'Remove blobs'"
run git -C server.git reflog expire --expire=now --all
run git -C server.git gc -q --prune=now
check server.git "$SECRET_COMMIT" GONE "secret commit on the server"
check server.git "$SECRET_BLOB"   GONE "secret.txt blob on the server"
can_fetch "$SECRET_COMMIT" 2 REFUSED
say "# but nobody can clean the copies that were already taken:"
check bob   "$SECRET_BLOB" PRESENT "in Bob's clone"
check alice "$SECRET_BLOB" PRESENT "in Alice's own original repo (local reflog)"
run git -C bob show "$SECRET_COMMIT:secret.txt"

hr "Summary"
cat <<'EOF'
   - rebase/reset + force push : only moves the branch; old objects stay on the server
   - filter-repo + force push  : rewrites history, but old objects stay on the server
   - server-created refs (PR/MR) cannot be force pushed over and keep objects reachable
   - plain git gc removes nothing (grace period + reflog); the server must expire reflog + gc --prune=now
   - clones/forks/mirrors others already pulled can never be cleaned  =>  always rotate the secret first
EOF

hr "Result"
if [ "$MISMATCHES" -eq 0 ]; then
  say "all $CHECKS checks matched the expected results"
else
  say "$MISMATCHES of $CHECKS checks did NOT match the expected results (see UNEXPECTED above)"
  exit 1
fi
