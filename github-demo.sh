#!/usr/bin/env bash
# Runs the experiment against this repository on real GitHub.
# Meant to run in GitHub Actions (see .github/workflows/repro.yml, "Run workflow").
#
#   1. push a commit with a FAKE secret to a temporary branch
#   2. remove it with git filter-repo and force push
#   3. delete the branch entirely
#   4. ask GitHub for the commit by SHA, as an outsider with no clone
#
# WARNING: this deliberately leaves an unreachable commit with a fake secret in the
# repository on GitHub. That is the point of the demo. Never put a real secret here.
#
# Needs: GITHUB_REPOSITORY (owner/repo), GH_TOKEN with contents: write, git-filter-repo, gh.
# Run from a full clone (fetch-depth: 0) of the repository.
set -euo pipefail
: "${GITHUB_REPOSITORY:?set GITHUB_REPOSITORY=owner/repo}" "${GH_TOKEN:?set GH_TOKEN}"

REPO="$GITHUB_REPOSITORY"
RUN="${GITHUB_RUN_ID:-local}-$(date +%s)"
BRANCH="leak-demo/$RUN"
FAKE="FAKE_SECRET=not-a-real-secret-$RUN"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"

hr()  { printf '\n== %s ==\n' "$*"; }
say() { printf '   %s\n' "$*"; }

git config user.name  "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
ORIGIN_URL=$(git remote get-url origin)

# ----------------------------------------------------------------------
hr "1. Push a fake secret to a temporary branch: $BRANCH"
git switch -q -c "$BRANCH"
echo "$FAKE" > secret.txt
git add secret.txt && git commit -qm "add config (oops, fake secret)"
echo "more work $RUN" > demo.txt
git add demo.txt && git commit -qm "more work"
git push -q origin "$BRANCH"
SECRET_COMMIT=$(git rev-parse HEAD~1)
say "secret commit: $SECRET_COMMIT"
say "fake secret  : $FAKE"

# ----------------------------------------------------------------------
hr "2. Remove secret.txt with git filter-repo (this branch only) and force push"
git filter-repo --quiet --force --refs "$BRANCH" --invert-paths --path secret.txt
git remote get-url origin >/dev/null 2>&1 || git remote add origin "$ORIGIN_URL"
say "commits on the branch that still contain secret.txt: $(git log --oneline "$BRANCH" -- secret.txt | wc -l | tr -d ' ')"
git push -q --force origin "$BRANCH"

# ----------------------------------------------------------------------
hr "3. Delete the branch on GitHub"
git push -q origin --delete "$BRANCH"
if git ls-remote --exit-code origin "refs/heads/$BRANCH" >/dev/null 2>&1; then
  say "branch still exists?!"; exit 1
fi
say "branch is gone; no branch or tag on GitHub contains $SECRET_COMMIT"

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
    record "$expected" SKIPPED "$u" "$desc (private repo: open it in a browser while signed in)"
    CHECKS=$((CHECKS - 1)); [ "$expected" != SKIPPED ] && MISMATCHES=$((MISMATCHES - 1))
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

# ----------------------------------------------------------------------
hr "4. Still visible on GitHub (open these URLs yourself: no clone, no branch needed)"
ROWS+=$'\n### Still visible on GitHub\n\n| Result | URL | Detail |\n|---|---|---|\n'
url VISIBLE "https://github.com/$REPO/commit/$SECRET_COMMIT"                 "commit page with the diff"            body
url VISIBLE "https://github.com/$REPO/commit/$SECRET_COMMIT.patch"           "commit as a patch"                    body
url VISIBLE "https://github.com/$REPO/commit/$SECRET_COMMIT.diff"            "commit as a diff"                     body
url VISIBLE "https://github.com/$REPO/blob/$SECRET_COMMIT/secret.txt"        "file view at that commit"             body
url VISIBLE "https://github.com/$REPO/raw/$SECRET_COMMIT/secret.txt"         "raw file"                             body
url VISIBLE "https://raw.githubusercontent.com/$REPO/$SECRET_COMMIT/secret.txt" "raw file (raw host)"               body
url VISIBLE "https://github.com/$REPO/tree/$SECRET_COMMIT"                   "browse the whole tree at that commit"
url VISIBLE "https://github.com/$REPO/archive/$SECRET_COMMIT.zip"            "download the tree as a zip"
url VISIBLE "https://api.github.com/repos/$REPO/commits/$SECRET_COMMIT"      "REST API: the commit"
url VISIBLE "https://api.github.com/repos/$REPO/contents/secret.txt?ref=$SECRET_COMMIT" "REST API: the file (base64)"

OUTSIDER=$(mktemp -d); git init -q "$OUTSIDER"; got=NOT_VISIBLE; detail="git fetch refused the SHA"
if git -C "$OUTSIDER" -c http.extraHeader="Authorization: Basic $AUTH" \
     fetch -q "https://github.com/$REPO" "$SECRET_COMMIT" 2>/dev/null; then
  if [ "$(git -C "$OUTSIDER" show FETCH_HEAD:secret.txt 2>/dev/null)" = "$FAKE" ]; then
    got=VISIBLE; detail="git fetch by SHA into an empty repo, secret.txt matches the fake secret"
  else detail="git fetch by SHA worked, but secret.txt did not match"; fi
fi
rm -rf "$OUTSIDER"
record VISIBLE "$got" "git fetch https://github.com/$REPO $SECRET_COMMIT" "$detail"

# ----------------------------------------------------------------------
hr "5. Not visible in the repository itself (branches, main, a fresh clone)"
ROWS+=$'\n### Not visible in the repository itself\n\n| Result | Where | Detail |\n|---|---|---|\n'
url NOT_VISIBLE "https://github.com/$REPO/tree/$BRANCH"                       "the deleted branch"
url NOT_VISIBLE "https://github.com/$REPO/blob/main/secret.txt"               "secret.txt on main"
url NOT_VISIBLE "https://api.github.com/repos/$REPO/branches/$BRANCH"         "REST API: the deleted branch"

CLONE=$(mktemp -d)
if git -c http.extraHeader="Authorization: Basic $AUTH" clone -q --bare "https://github.com/$REPO" "$CLONE/repo.git"; then
  IN_CLONE=$(git -C "$CLONE/repo.git" cat-file -e "$SECRET_COMMIT" 2>/dev/null && echo VISIBLE || echo NOT_VISIBLE)
  TOUCHING=$(git -C "$CLONE/repo.git" log --all --oneline -- secret.txt | wc -l | tr -d ' ')
  BRANCHES=$(git -C "$CLONE/repo.git" for-each-ref --format='%(refname:short)' refs/heads refs/tags | tr '\n' ' ')
  record NOT_VISIBLE "$IN_CLONE" "git clone https://github.com/$REPO" \
    "fresh clone of every branch and tag (${BRANCHES% }): secret commit present? $IN_CLONE"
  record 0 "$TOUCHING" "git log --all -- secret.txt (in that clone)" "$TOUCHING commits touch secret.txt"
else
  record NOT_VISIBLE ERROR "git clone https://github.com/$REPO" "clone failed"
fi
rm -rf "$CLONE"
rm -f "$BODY"

{
  echo "## Real GitHub demo"
  echo
  echo "Fake secret \`$FAKE\` was pushed in commit \`$SECRET_COMMIT\` on branch \`$BRANCH\`,"
  echo "then removed with \`git filter-repo\` + force push, then the branch was deleted."
  printf '%s\n' "$ROWS"
} >> "$SUMMARY"

# ----------------------------------------------------------------------
hr "Result"
if [ "$MISMATCHES" -eq 0 ]; then
  say "all $CHECKS checks matched: GitHub still serves the fake secret by SHA,"
  say "while the branch, main and a fresh clone show no trace of it"
else
  say "$MISMATCHES of $CHECKS checks did NOT match the expected results (see UNEXPECTED above)"
  exit 1
fi
