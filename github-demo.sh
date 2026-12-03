#!/usr/bin/env bash
# Real use case, on this repository on real GitHub:
# "I accidentally pushed a secret, then cleaned it out of the history with git filter-repo.
#  Every commit got a new SHA... but anyone who knows an old SHA can still read the file."
#
# The branch DEMO_BRANCH plays the role of a project's main branch. It is an orphan branch
# (its own history, unrelated to this repo's main), recreated on every run:
#
#   1. a small project history is pushed, with config/.env (FAKE password) committed by mistake
#      and more work committed on top of it
#   2. the "naive fix": delete config/.env in a new commit  -> still in the history
#   3. the proper fix: git filter-repo removes config/.env from every commit, then force push
#      -> every commit from the leak onward gets a new SHA; the branch is kept
#   4. the OLD SHAs are opened on GitHub as an outsider: the file is still there
#   5. the repository itself (branch, file, commit list, fresh clone) shows no trace of it
#
# Every command is printed as "$ command" before it runs, followed by its real output,
# so the log can be read (and copied) step by step. Tokens are always shown as ***.
#
# WARNING: every run leaves unreachable commits with a fake secret in the repository on GitHub.
# That is the point of the demo. Only GitHub Support can remove them. Never use a real secret.
#
# Needs: GITHUB_REPOSITORY (owner/repo), GH_TOKEN with contents: write, git-filter-repo, gh, curl.
set -euo pipefail
: "${GITHUB_REPOSITORY:?set GITHUB_REPOSITORY=owner/repo}" "${GH_TOKEN:?set GH_TOKEN}"

REPO="$GITHUB_REPOSITORY"
# DEMO_STYLE=filter-repo  : git filter-repo --refs <branch> in the existing checkout
# DEMO_STYLE=github-docs  : the steps from GitHub's "Removing sensitive data" docs
#                           (fresh clone, git-filter-repo --sensitive-data-removal, changed-refs)
STYLE="${DEMO_STYLE:-filter-repo}"
case "$STYLE" in
  filter-repo) DEFAULT_BRANCH=demo-leaked-secret ;;
  github-docs) DEFAULT_BRANCH=demo-leaked-secret-github ;;
  *) echo "DEMO_STYLE must be filter-repo or github-docs" >&2; exit 2 ;;
esac
BRANCH="${DEMO_BRANCH:-$DEFAULT_BRANCH}"
RUN="${GITHUB_RUN_ID:-local}-$(date +%s)"
FAKE="DB_PASSWORD=fake-not-a-real-password-$RUN"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"
WEB="https://github.com/$REPO"

hr()   { printf '\n\033[1;36m== %s ==\033[0m\n' "$*"; }
say()  { printf '   %s\n' "$*"; }
# q <args...>: quote arguments the way you would type them in a shell
q() {
  local a out=""
  for a in "$@"; do
    if [[ "$a" =~ ^[A-Za-z0-9_./:@%=+,-]+$ ]]; then out+="$a "; else out+="'${a//\'/\'\\\'\'}' "; fi
  done
  printf '%s' "${out% }"
}
show() { printf '   \033[1;34m$ %s\033[0m\n' "$*"; }
# indent a command's output; progress lines redrawn with \r (filter-repo's "Parsed N commits")
# are split onto their own lines and only the last one is kept
out()  {
  sed -E 's/^\r+//; s/\r+/\n/g' | sed -E 's/^(Parsed [0-9]+ commits)(.+)$/\1\n\2/' |
    awk '/^Parsed [0-9]+ commits$/ { p = $0; next } p { print p; p = "" } { print } END { if (p) print p }' |
    sed 's/^/     /'
}
run()  { show "$(q "$@")"; "$@" 2>&1 | out; return "${PIPESTATUS[0]}"; }
# put '>'|'>>' <file>, content on stdin: write the file and show it as the heredoc you would type
put() {
  local op="$1" f="$2" content
  content=$(cat)
  show "cat $op $f <<'EOF'"
  printf '%s\nEOF\n' "$content" | sed 's/^/     /'
  if [ "$op" = '>' ]; then printf '%s\n' "$content" > "$f"; else printf '%s\n' "$content" >> "$f"; fi
}

PRIVATE=$(gh api "repos/$REPO" --jq .private 2>/dev/null || echo unknown)
AUTH=$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')
# gitgh <git args...>: a git command that talks to GitHub. A public repo needs no credentials
# (exactly what an outsider has); a private one gets the token, which is never printed.
gitgh() {
  if [ "$PRIVATE" = false ]; then run git "$@"; return; fi
  show "git -c http.extraHeader='Authorization: Basic ***' $(q "$@")"
  git -c http.extraHeader="Authorization: Basic $AUTH" "$@" 2>&1 | out
  return "${PIPESTATUS[0]}"
}

git config user.name  "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
ORIGIN_URL=$(git remote get-url origin)

# ----------------------------------------------------------------------
hr "1. A project history where a secret gets committed by mistake (branch: $BRANCH)"
run git switch --orphan "$BRANCH"
run git clean -qfdx

put '>' README.md <<'EOF'
# acme-api

Tiny demo service.
EOF
put '>' requirements.txt <<'EOF'
flask==3.0.3
EOF
put '>' app.py <<'EOF'
from flask import Flask

app = Flask(__name__)


@app.get("/")
def index():
    return "ok"
EOF
run git add -A
run git commit -qm "Initial commit"

say ""
say "# the mistake: the real config file gets committed"
run mkdir -p config
put '>' config/.env <<EOF
DB_HOST=db.internal
DB_USER=acme
$FAKE
EOF
put '>' app.py <<'EOF'
import os

from dotenv import load_dotenv
from flask import Flask

load_dotenv("config/.env")
DB_PASSWORD = os.environ["DB_PASSWORD"]

app = Flask(__name__)


@app.get("/")
def index():
    return "ok"
EOF
put '>>' requirements.txt <<'EOF'
python-dotenv==1.0.1
EOF
run git add -A
run git commit -qm "Add database config"

say ""
say "# work continues on top of it"
put '>>' app.py <<'EOF'


@app.get("/users")
def users():
    return []
EOF
run git add -A
run git commit -qm "Add /users endpoint"

put '>>' README.md <<'EOF'

## Setup

    pip install -r requirements.txt
    flask run
EOF
run git add -A
run git commit -qm "Add setup steps to README"

say ""
say "# --force only because the branch already exists from the previous demo run"
run git push --force origin "$BRANCH"
run git log --oneline "$BRANCH"
LEAK_COMMIT=$(git rev-parse HEAD~2)   # "Add database config"

# ----------------------------------------------------------------------
hr "2. Naive fix: delete config/.env in a new commit"
run git rm -q config/.env
put '>' .gitignore <<'EOF'
config/.env
EOF
run mkdir -p config
put '>' config/.env.example <<'EOF'
DB_HOST=
DB_USER=
DB_PASSWORD=
EOF
run git add -A
run git commit -qm "Remove .env from repo, add .env.example"
run git push origin "$BRANCH"
say ""
say "# config/.env is gone from the branch tip, but the history still has it:"
run git log --oneline "$BRANCH" -- config/.env
run git show "${LEAK_COMMIT:0:7}:config/.env"

# ----------------------------------------------------------------------
mapfile -t OLD < <(git rev-list --reverse "$BRANCH")
mapfile -t MSG < <(git log --reverse --format=%s "$BRANCH")
if [ "$STYLE" = github-docs ]; then
  hr "3. Proper fix, following GitHub's docs: fresh clone, git-filter-repo --sensitive-data-removal, force push"
  say "# https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/removing-sensitive-data-from-a-repository"
  say "# Two deliberate differences from the docs, both to keep this repo's real main untouched:"
  say "#   - clone only this branch, and add --no-fetch (otherwise --sensitive-data-removal fetches"
  say "#     every ref of this repo, and rewrites main too: its signed commits all get new SHAs)"
  say "#   - push only this branch instead of 'git push --force --mirror origin'"
  say ""
  say "# docs step: clone the repository"
  CLEAN=/tmp/acme-api; rm -rf "$CLEAN"
  gitgh clone --single-branch --branch "$BRANCH" "${DEMO_CLONE_URL:-https://github.com/$REPO}" "$CLEAN"
  show "cd $CLEAN"; cd "$CLEAN"
  say "# docs step: run git-filter-repo to clean up the sensitive data"
  run git-filter-repo --sensitive-data-removal --no-fetch --invert-paths --path config/.env
  mapfile -t NEW < <(git rev-list --reverse "$BRANCH")
  say "# docs step: double-check that the file is gone from every commit (no output):"
  run git log --oneline --all -- config/.env
  say "# docs step: find out how many pull requests are affected"
  show "grep -c '^refs/pull/.*/head\$' .git/filter-repo/changed-refs"
  { grep -c '^refs/pull/.*/head$' .git/filter-repo/changed-refs || true; } | out
  run cat .git/filter-repo/changed-refs
  say "# docs step: force push (the docs use --mirror for every ref; here only the demo branch)"
  say "# a fresh clone has no push credentials; give it the workflow token the way actions/checkout does"
  show "git config http.https://github.com/.extraheader 'AUTHORIZATION: basic ***'"
  git config http.https://github.com/.extraheader "AUTHORIZATION: basic $AUTH"
  run git push --force origin "$BRANCH"
else
  hr "3. Proper fix: git filter-repo removes config/.env from every commit, then force push"
  say "# --refs limits the rewrite to the demo branch; on a real project you would rewrite everything"
  run git filter-repo --force --refs "$BRANCH" --invert-paths --path config/.env
  if ! git remote get-url origin >/dev/null 2>&1; then
    say "# filter-repo removed the 'origin' remote to prevent accidental pushes; add it back"
    run git remote add origin "$ORIGIN_URL"
  fi
  mapfile -t NEW < <(git rev-list --reverse "$BRANCH")
  say ""
  say "# no commit touches config/.env any more (no output):"
  run git log --oneline "$BRANCH" -- config/.env
  run git push --force origin "$BRANCH"
fi
run git log --oneline "$BRANCH"
echo
printf '   %-42s %-9s    %-9s  %s\n' "commit" "old SHA" "new SHA" ""
for i in "${!OLD[@]}"; do
  if [ "${OLD[$i]}" = "${NEW[$i]:-}" ]; then note="unchanged (before the leak)"; else note="rewritten"; fi
  printf '   %-42s %-9s -> %-9s  %s\n' "${MSG[$i]}" "${OLD[$i]:0:7}" "${NEW[$i]:0:7}" "$note"
done
say ""
say "see the new history: $WEB/commits/$BRANCH"

# ----------------------------------------------------------------------
# Every check below states what this demo expects. A mismatch is marked UNEXPECTED
# and fails the job at the end.
CHECKS=0; MISMATCHES=0; ROWS=""
BODY=$(mktemp)

# record <expected> <got> <what> <detail> [print-what]
record() {
  local mark=""
  CHECKS=$((CHECKS + 1))
  if [ "$1" != "$2" ]; then MISMATCHES=$((MISMATCHES + 1)); mark="   <-- UNEXPECTED, expected $1"; fi
  if [ "${5:-yes}" = yes ]; then printf '   %-13s %s\n' "[$2]" "$3"; printf '   %-13s %s%s\n' "" "$4" "$mark"
  else printf '   %-13s %s%s\n' "[$2]" "$4" "$mark"; fi
  echo
  ROWS+="| **$2** | $3 | $4${mark:+ ⚠️ expected $1} |"$'\n'
}

# url <expected VISIBLE|NOT_VISIBLE> <url> <description> [check-body]
# VISIBLE = HTTP 200 and, when check-body is given, the fake secret is in the response.
# NOT_VISIBLE = HTTP 404. Any other status is ERROR, which never counts as a match.
# Pages on github.com are fetched with no credentials, exactly like any visitor.
url() {
  local expected="$1" u="$2" desc="$3" check_body="${4:-}" code got=NOT_VISIBLE has="" hdr=() shown=""
  if [ "$PRIVATE" = true ] && [[ "$u" == https://github.com/* ]]; then
    printf '   %-13s %s\n   %-13s %s\n\n' "[SKIPPED]" "$u" "" "$desc (private repo: open it in a browser while signed in)"
    return
  fi
  # the API and raw host accept the token; it also avoids the shared-IP rate limit on runners
  if [[ "$u" == https://api.github.com/* || "$u" == https://raw.githubusercontent.com/* ]]; then
    hdr=(-H "Authorization: Bearer $GH_TOKEN"); shown="-H 'Authorization: Bearer ***' "
  fi
  if [ -n "$check_body" ]; then
    show "curl -sL $shown$(q "$u") | grep -oF $(q "$FAKE") | head -1"
  else
    show "curl -sL $shown-o /dev/null -w '%{http_code}' $(q "$u")"
  fi
  code=$(curl -sL "${hdr[@]}" -o "$BODY" -w '%{http_code}' "$u" || echo 000)
  if [ -n "$check_body" ]; then
    grep -oF "$FAKE" "$BODY" | head -1 | sed 's/^/     /' || true
  else
    printf '     %s\n' "$code"
  fi
  if [ "$code" = 200 ]; then
    if [ -z "$check_body" ]; then got=VISIBLE
    elif grep -qF "$FAKE" "$BODY"; then got=VISIBLE; has=", fake secret is in the response"
    else has=", but the fake secret is NOT in the response"; fi
  elif [ "$code" != 404 ]; then
    got=ERROR   # 403, 429, 5xx...: not proof of anything either way
  fi
  record "$expected" "$got" "$u" "HTTP $code - $desc$has" no
}

ROWS+=$'\n### History rewritten by git filter-repo\n\n| Commit | Old SHA (still on GitHub) | New SHA (on the branch) |\n|---|---|---|\n'
for i in "${!OLD[@]}"; do
  ROWS+="| ${MSG[$i]} | [\`${OLD[$i]:0:7}\`]($WEB/commit/${OLD[$i]}) | [\`${NEW[$i]:0:7}\`]($WEB/commit/${NEW[$i]}) |"$'\n'
done

hr "3b. Did filter-repo really rewrite the history?"
ROWS+=$'\n### Checks\n\n| Result | What | Detail |\n|---|---|---|\n'
record SAME "$([ "${OLD[0]}" = "${NEW[0]}" ] && echo SAME || echo CHANGED)" \
  "${MSG[0]}: ${OLD[0]:0:7} -> ${NEW[0]:0:7}" "the commit before the leak keeps its SHA"
for i in 1 2 3 4; do
  record CHANGED "$([ "${OLD[$i]}" = "${NEW[$i]:-}" ] && echo SAME || echo CHANGED)" \
    "${MSG[$i]}: ${OLD[$i]:0:7} -> ${NEW[$i]:0:7}" "every commit from the leak onward gets a new SHA"
done

# ----------------------------------------------------------------------
hr "4. Still visible on GitHub, using the OLD SHAs (open these yourself)"
ROWS+=$'| | **Still visible on GitHub (old SHAs)** | |\n'
L=${OLD[1]}; L3=${OLD[3]}
url VISIBLE "$WEB/commit/$L"                                "commit page of the leak, the diff shows the password" body
url VISIBLE "$WEB/commit/$L.patch"                          "the leak as a patch"                                   body
url VISIBLE "$WEB/blob/$L/config/.env"                      "config/.env at the leak commit"                        body
url VISIBLE "$WEB/blob/$L3/config/.env"                     "config/.env at a LATER old commit (${MSG[3]})"         body
url VISIBLE "https://raw.githubusercontent.com/$REPO/$L/config/.env" "raw file"                                     body
url VISIBLE "$WEB/archive/$L3.zip"                          "the whole old tree as a zip"
url VISIBLE "https://api.github.com/repos/$REPO/commits/$L" "REST API: the leak commit"                             body

say "# an outsider with an empty repo fetches the old commit by SHA"
OUTSIDER=/tmp/outsider; rm -rf "$OUTSIDER"
run git init -q "$OUTSIDER"
got=NOT_VISIBLE; detail="git fetch refused the SHA"
if gitgh -C "$OUTSIDER" fetch -q "https://github.com/$REPO" "$L"; then
  show "git -C $OUTSIDER show FETCH_HEAD:config/.env"
  CONTENT=$(git -C "$OUTSIDER" show FETCH_HEAD:config/.env 2>&1 || true)
  printf '%s\n' "$CONTENT" | sed 's/^/     /'
  if grep -qxF "$FAKE" <<<"$CONTENT"; then
    got=VISIBLE; detail="git fetch <old sha> into an empty repo, config/.env has the fake password"
  else detail="git fetch by SHA worked, but config/.env did not match"; fi
fi
rm -rf "$OUTSIDER"
record VISIBLE "$got" "git fetch $WEB ${L:0:7}" "$detail" no

# ----------------------------------------------------------------------
hr "5. Not visible in the repository itself"
ROWS+=$'| | **Not visible in the repository itself** | |\n'
url NOT_VISIBLE "$WEB/blob/$BRANCH/config/.env"  "config/.env on the branch"

API_URL="https://api.github.com/repos/$REPO/commits?sha=$BRANCH&per_page=100"
show "curl -s -H 'Authorization: Bearer ***' $(q "$API_URL") | grep -o '\"sha\": *\"[0-9a-f]*\"'"
BRANCH_SHAS=$(curl -s -H "Authorization: Bearer $GH_TOKEN" "$API_URL" | grep -o '"sha": *"[0-9a-f]\{40\}"' || true)
printf '%s\n' "$BRANCH_SHAS" | sort -u | sed 's/^/     /'
got=NOT_VISIBLE
for i in 1 2 3 4; do grep -qF "${OLD[$i]}" <<<"$BRANCH_SHAS" && got=VISIBLE; done
grep -qF "${NEW[4]}" <<<"$BRANCH_SHAS" || got=ERROR   # the API must at least show the new tip
record NOT_VISIBLE "$got" "$WEB/commits/$BRANCH" "the branch's commit list (and the parents listed in it) contains none of the old rewritten SHAs" no

say "# a fresh clone of every branch and tag"
CLONE=/tmp/fresh-clone.git; rm -rf "$CLONE"
if gitgh clone -q --bare "https://github.com/$REPO" "$CLONE"; then
  show "git -C $CLONE cat-file -e ${L} && echo present || echo 'not present'"
  IN_CLONE=$(git -C "$CLONE" cat-file -e "$L" 2>/dev/null && echo VISIBLE || echo NOT_VISIBLE)
  [ "$IN_CLONE" = VISIBLE ] && say "  present" || say "  not present"
  record NOT_VISIBLE "$IN_CLONE" "git clone $WEB" "the old leak commit is not in a fresh clone" no
  run git -C "$CLONE" log --all --oneline -- config/.env
  TOUCHING=$(git -C "$CLONE" log --all --oneline -- config/.env | wc -l | tr -d ' ')
  record 0 "$TOUCHING" "git log --all -- config/.env (in that clone)" "$TOUCHING commits touch config/.env (no output above)" no
else
  record NOT_VISIBLE ERROR "git clone $WEB" "clone failed" no
fi
rm -rf "$CLONE" "$BODY"

{
  echo "## Real GitHub demo ($STYLE): leaked secret removed with git filter-repo"
  echo
  echo "Fake secret \`$FAKE\` was committed in \`config/.env\` on branch [\`$BRANCH\`]($WEB/commits/$BRANCH),"
  echo "removed from every commit with \`git filter-repo\`, and force pushed. The branch now shows only the new SHAs,"
  echo "but every old SHA below still opens on GitHub with the password in it."
  echo "Every command that ran is in the job log, prefixed with \`\$\`."
  printf '%s\n' "$ROWS"
} >> "$SUMMARY"

# ----------------------------------------------------------------------
hr "Result"
if [ "$MISMATCHES" -eq 0 ]; then
  say "all $CHECKS checks matched: the history was rewritten and the branch is clean,"
  say "but GitHub still serves the fake password to anyone who knows an old SHA"
else
  say "$MISMATCHES of $CHECKS checks did NOT match the expected results (see UNEXPECTED above)"
  exit 1
fi
