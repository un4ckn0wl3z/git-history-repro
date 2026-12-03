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
hr "4. Ask GitHub for the commit by SHA (no clone, no ref)"
API=NOT_FOUND; API_CONTENT=-
if gh api "repos/$REPO/commits/$SECRET_COMMIT" --jq .sha >/dev/null 2>&1; then
  API=FOUND
  API_CONTENT=$(gh api "repos/$REPO/contents/secret.txt?ref=$SECRET_COMMIT" --jq .content 2>/dev/null | base64 -d 2>/dev/null || echo -)
fi
say "REST API  GET /repos/$REPO/commits/<sha> : $API"
say "          secret.txt at that commit       : $API_CONTENT"

FETCH=REFUSED; FETCH_CONTENT=-
OUTSIDER=$(mktemp -d)
git init -q "$OUTSIDER"
AUTH=$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')
if git -C "$OUTSIDER" -c http.extraHeader="Authorization: Basic $AUTH" \
     fetch -q "https://github.com/$REPO" "$SECRET_COMMIT" 2>/dev/null; then
  FETCH=FETCHED
  FETCH_CONTENT=$(git -C "$OUTSIDER" show FETCH_HEAD:secret.txt 2>/dev/null || echo -)
fi
rm -rf "$OUTSIDER"
say "git fetch <sha> into an empty repo        : $FETCH"
say "          secret.txt at that commit       : $FETCH_CONTENT"
say "open it in a browser: https://github.com/$REPO/commit/$SECRET_COMMIT"

cat >> "$SUMMARY" <<EOF
## Real GitHub demo

| Step | |
|---|---|
| Pushed fake secret to | \`$BRANCH\` |
| Secret commit | [\`${SECRET_COMMIT:0:7}\`](https://github.com/$REPO/commit/$SECRET_COMMIT) |
| Then | \`git filter-repo\` + force push, then deleted the branch |
| REST API \`commits/<sha>\` | **$API** |
| \`git fetch <sha>\` into an empty repo | **$FETCH** |
| \`secret.txt\` read back | \`${API_CONTENT}\` / \`${FETCH_CONTENT}\` |

Click the commit link: GitHub still serves it, with a banner saying it does not belong to any branch of this repository.
EOF

# ----------------------------------------------------------------------
hr "Result"
if [ "$API" = FOUND ] && [ "$API_CONTENT" = "$FAKE" ]; then
  say "GitHub still serves the commit and the fake secret after filter-repo + force push + branch delete"
else
  say "UNEXPECTED: GitHub did not return the secret commit through the API"
  exit 1
fi
