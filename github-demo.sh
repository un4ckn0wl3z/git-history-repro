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
# WARNING: every run leaves unreachable commits with a fake secret in the repository on GitHub.
# That is the point of the demo. Only GitHub Support can remove them. Never use a real secret.
#
# Needs: GITHUB_REPOSITORY (owner/repo), GH_TOKEN with contents: write, git-filter-repo, gh, curl.
set -euo pipefail
: "${GITHUB_REPOSITORY:?set GITHUB_REPOSITORY=owner/repo}" "${GH_TOKEN:?set GH_TOKEN}"

REPO="$GITHUB_REPOSITORY"
BRANCH="${DEMO_BRANCH:-demo-leaked-secret}"
RUN="${GITHUB_RUN_ID:-local}-$(date +%s)"
FAKE="DB_PASSWORD=fake-not-a-real-password-$RUN"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"
WEB="https://github.com/$REPO"

hr()  { printf '\n== %s ==\n' "$*"; }
say() { printf '   %s\n' "$*"; }

git config user.name  "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
ORIGIN_URL=$(git remote get-url origin)

# ----------------------------------------------------------------------
hr "1. A project history where a secret gets committed by mistake (branch: $BRANCH)"
git switch -q --orphan "$BRANCH"
git clean -qfdx

commit() { git add -A && git commit -qm "$1"; }

printf '# acme-api\n\nTiny demo service.\n' > README.md
printf 'flask==3.0.3\n' > requirements.txt
printf 'from flask import Flask\n\napp = Flask(__name__)\n\n@app.get("/")\ndef index():\n    return "ok"\n' > app.py
commit "Initial commit"

mkdir -p config
printf 'DB_HOST=db.internal\nDB_USER=acme\n%s\n' "$FAKE" > config/.env
printf 'import os\nfrom dotenv import load_dotenv\n' | cat - app.py > app.tmp && mv app.tmp app.py
printf '\nload_dotenv("config/.env")\nDB_PASSWORD = os.environ["DB_PASSWORD"]\n' >> app.py
printf 'python-dotenv==1.0.1\n' >> requirements.txt
commit "Add database config"

printf '\n@app.get("/users")\ndef users():\n    return []\n' >> app.py
commit "Add /users endpoint"

printf '\n## Setup\n\n    pip install -r requirements.txt\n    flask run\n' >> README.md
commit "Add setup steps to README"

git push -q --force origin "$BRANCH"
LEAK_COMMIT=$(git rev-parse HEAD~2)   # "Add database config"
say "pushed 4 commits; config/.env with the fake password was added in $(git rev-parse --short "$LEAK_COMMIT")"
say "fake secret: $FAKE"

# ----------------------------------------------------------------------
hr "2. Naive fix: delete config/.env in a new commit"
git rm -q config/.env
printf 'config/.env\n' > .gitignore
mkdir -p config
printf 'DB_HOST=\nDB_USER=\nDB_PASSWORD=\n' > config/.env.example
commit "Remove .env from repo, add .env.example"
git push -q origin "$BRANCH"
say "config/.env is gone from the branch tip, but $(git log --oneline "$BRANCH" -- config/.env | wc -l | tr -d ' ') commits in the history still touch it"
say "so the proper fix is to rewrite the history:"

# ----------------------------------------------------------------------
hr "3. Proper fix: git filter-repo removes config/.env from every commit, then force push"
mapfile -t OLD < <(git rev-list --reverse "$BRANCH")
mapfile -t MSG < <(git log --reverse --format=%s "$BRANCH")
git filter-repo --quiet --force --refs "$BRANCH" --invert-paths --path config/.env
git remote get-url origin >/dev/null 2>&1 || git remote add origin "$ORIGIN_URL"
mapfile -t NEW < <(git rev-list --reverse "$BRANCH")
git push -q --force origin "$BRANCH"
say "commits in the rewritten history that touch config/.env: $(git log --oneline "$BRANCH" -- config/.env | wc -l | tr -d ' ')"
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
PRIVATE=$(gh api "repos/$REPO" --jq .private 2>/dev/null || echo unknown)
AUTH=$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')
BODY=$(mktemp)

# record <expected> <got> <what> <detail>
record() {
  local mark=""
  CHECKS=$((CHECKS + 1))
  if [ "$1" != "$2" ]; then MISMATCHES=$((MISMATCHES + 1)); mark="   <-- UNEXPECTED, expected $1"; fi
  printf '   %-13s %s\n' "[$2]" "$3"
  printf '   %-13s %s%s\n' "" "$4" "$mark"
  ROWS+="| **$2** | $3 | $4${mark:+ ⚠️ expected $1} |"$'\n'
}

# url <expected VISIBLE|NOT_VISIBLE> <url> <description> [check-body]
# VISIBLE = HTTP 200 and, when check-body is given, the fake secret is in the response.
# NOT_VISIBLE = HTTP 404. Any other status is ERROR, which never counts as a match.
# Pages on github.com are fetched with no credentials, exactly like any visitor.
url() {
  local expected="$1" u="$2" desc="$3" check_body="${4:-}" code got=NOT_VISIBLE has="" hdr=()
  if [ "$PRIVATE" = true ] && [[ "$u" == https://github.com/* ]]; then
    printf '   %-13s %s\n   %-13s %s\n' "[SKIPPED]" "$u" "" "$desc (private repo: open it in a browser while signed in)"
    return
  fi
  # the API and raw host accept the token; it also avoids the shared-IP rate limit on runners
  [[ "$u" == https://api.github.com/* || "$u" == https://raw.githubusercontent.com/* ]] && \
    hdr=(-H "Authorization: Bearer $GH_TOKEN")
  code=$(curl -sL "${hdr[@]}" -o "$BODY" -w '%{http_code}' "$u" || echo 000)
  if [ "$code" = 200 ]; then
    if [ -z "$check_body" ]; then got=VISIBLE
    elif grep -qF "$FAKE" "$BODY"; then got=VISIBLE; has=", fake secret is in the response"
    else has=", but the fake secret is NOT in the response"; fi
  elif [ "$code" != 404 ]; then
    got=ERROR   # 403, 429, 5xx...: not proof of anything either way
  fi
  record "$expected" "$got" "$u" "HTTP $code - $desc$has"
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

OUTSIDER=$(mktemp -d); git init -q "$OUTSIDER"; got=NOT_VISIBLE; detail="git fetch refused the SHA"
if git -C "$OUTSIDER" -c http.extraHeader="Authorization: Basic $AUTH" \
     fetch -q "https://github.com/$REPO" "$L" 2>/dev/null; then
  if git -C "$OUTSIDER" show FETCH_HEAD:config/.env 2>/dev/null | grep -qxF "$FAKE"; then
    got=VISIBLE; detail="git fetch <old sha> into an empty repo, config/.env has the fake password"
  else detail="git fetch by SHA worked, but config/.env did not match"; fi
fi
rm -rf "$OUTSIDER"
record VISIBLE "$got" "git fetch $WEB ${L:0:7}" "$detail"

# ----------------------------------------------------------------------
hr "5. Not visible in the repository itself"
ROWS+=$'| | **Not visible in the repository itself** | |\n'
url NOT_VISIBLE "$WEB/blob/$BRANCH/config/.env"  "config/.env on the branch"

BRANCH_SHAS=$(curl -s -H "Authorization: Bearer $GH_TOKEN" \
  "https://api.github.com/repos/$REPO/commits?sha=$BRANCH&per_page=100" | grep -o '"sha": *"[0-9a-f]\{40\}"' || true)
got=NOT_VISIBLE
for i in 1 2 3 4; do grep -qF "${OLD[$i]}" <<<"$BRANCH_SHAS" && got=VISIBLE; done
grep -qF "${NEW[4]}" <<<"$BRANCH_SHAS" || got=ERROR   # the API must at least show the new tip
record NOT_VISIBLE "$got" "$WEB/commits/$BRANCH" "the branch's commit list contains none of the old rewritten SHAs"

CLONE=$(mktemp -d)
if git -c http.extraHeader="Authorization: Basic $AUTH" clone -q --bare "https://github.com/$REPO" "$CLONE/repo.git"; then
  IN_CLONE=$(git -C "$CLONE/repo.git" cat-file -e "$L" 2>/dev/null && echo VISIBLE || echo NOT_VISIBLE)
  TOUCHING=$(git -C "$CLONE/repo.git" log --all --oneline -- config/.env | wc -l | tr -d ' ')
  record NOT_VISIBLE "$IN_CLONE" "git clone $WEB" "fresh clone of every branch and tag: old leak commit present? $IN_CLONE"
  record 0 "$TOUCHING" "git log --all -- config/.env (in that clone)" "$TOUCHING commits touch config/.env"
else
  record NOT_VISIBLE ERROR "git clone $WEB" "clone failed"
fi
rm -rf "$CLONE" "$BODY"

{
  echo "## Real GitHub demo: leaked secret removed with git filter-repo"
  echo
  echo "Fake secret \`$FAKE\` was committed in \`config/.env\` on branch [\`$BRANCH\`]($WEB/commits/$BRANCH),"
  echo "removed from every commit with \`git filter-repo\`, and force pushed. The branch now shows only the new SHAs,"
  echo "but every old SHA below still opens on GitHub with the password in it."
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
