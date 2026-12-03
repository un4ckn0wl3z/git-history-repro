#!/usr/bin/env bash
# พิสูจน์ว่า "ลบ commit แล้ว force push" หรือ "git filter-repo แล้ว force push"
# ไม่ได้ทำให้ commit/ไฟล์ลับหายไปจาก server จริง
#
# ใช้ bare repo ในเครื่องแทน server (ทำงานแบบเดียวกับ Git host ทุกเจ้า)
# ไม่ต้องใช้ network ไม่ต้องมีบัญชี GitHub
set -euo pipefail

# ---------- ตั้งค่าให้ผลออกมาเหมือนกันทุกเครื่อง ----------
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=alice GIT_AUTHOR_EMAIL=alice@example.com
export GIT_COMMITTER_NAME=alice GIT_COMMITTER_EMAIL=alice@example.com
export GIT_ADVICE=0

command -v git-filter-repo >/dev/null || {
  echo "ต้องติดตั้ง git-filter-repo ก่อน:  pip install git-filter-repo  (หรือ brew/apt install git-filter-repo)"
  exit 1
}

WORK="${1:-$(cd "$(dirname "$0")" && pwd)/work}"
rm -rf "$WORK"; mkdir -p "$WORK"; cd "$WORK"
URL="file://$WORK/server.git"   # file:// บังคับให้คุยผ่าน protocol จริง (upload-pack) เหมือน remote

hr()    { printf '\n\033[1;36m== %s ==\033[0m\n' "$*"; }
say()   { printf '   %s\n' "$*"; }
# check <repo> <object> <ข้อความ>: บอกว่า object ยังอยู่ใน repo นั้นไหม
check() {
  if git -C "$1" cat-file -e "$2" 2>/dev/null; then
    printf '   \033[1;31m[ยังอยู่]\033[0m %s\n' "$3"
  else
    printf '   \033[1;32m[หายแล้ว]\033[0m %s\n' "$3"
  fi
}
# can_fetch <sha> [protocol]: ลองให้ "คนนอก" ที่ไม่เคย clone มาก่อน ดึง commit ด้วย SHA ตรง ๆ
can_fetch() {
  local proto="${2:-2}"
  rm -rf outsider; git init -q outsider
  if git -C outsider -c protocol.version="$proto" fetch -q "$URL" "$1" 2>/dev/null; then
    printf '   \033[1;31m[ดึงได้]\033[0m protocol v%s: คนนอก fetch %s ด้วย SHA ได้ ได้เนื้อหา: %s\n' \
      "$proto" "${1:0:7}" "$(git -C outsider show FETCH_HEAD:secret.txt 2>/dev/null || echo '-')"
  else
    printf '   \033[1;32m[ดึงไม่ได้]\033[0m protocol v%s: คนนอก fetch %s ด้วย SHA ไม่ได้\n' "$proto" "${1:0:7}"
  fi
}

# ======================================================================
hr "0. สร้าง server และ push ไฟล์ลับขึ้นไป"
git init -q --bare -b main server.git
# server ของ Git host จริงเก็บ reflog ไว้ (Bitbucket/GitLab/GitHub ต่างก็มี) จำลองด้วย:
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
say "commit ที่มีความลับ : $SECRET_COMMIT"
say "blob ของ secret.txt : $SECRET_BLOB"

# bob clone ไปก่อนที่ alice จะรู้ตัว (เทียบได้กับ fork / mirror / CI cache)
git clone -q "$URL" bob 2>/dev/null
# จำลอง PR: GitHub/GitLab/Gitea สร้าง ref ฝั่ง server ให้เองเวลามีคนเปิด PR
# (refs/pull/N/head, refs/merge-requests/N/head) ซึ่ง owner force push ทับไม่ได้
git -C alice push -q origin "$SECRET_COMMIT:refs/pull/1/head"
say "bob clone ไปแล้ว และมี PR #1 ชี้ไปที่ commit ที่มีความลับ"

# ======================================================================
hr "1. วิธีที่ 1: ลบ commit ด้วย rebase แล้ว force push"
cd alice
git rebase -q --onto HEAD~2 HEAD~1      # ตัด commit ที่มีความลับทิ้ง
git push -q --force origin main
cd ..
say "main บน server ตอนนี้:"
git -C server.git log --oneline main | sed 's/^/     /'
say "secret.txt อยู่ใน main ไหม: $(git -C server.git cat-file -e main:secret.txt 2>/dev/null && echo มี || echo ไม่มี)"
echo
check server.git "$SECRET_COMMIT" "commit ลับ ยังอยู่บน server"
check server.git "$SECRET_BLOB"   "blob secret.txt ยังอยู่บน server"
say "เนื้อหาที่อ่านได้จาก server ด้วย SHA: $(git -C server.git cat-file -p "$SECRET_BLOB")"
check bob "$SECRET_COMMIT" "commit ลับ ยังอยู่ใน clone ของ bob"

# ======================================================================
hr "2. วิธีที่ 2: git filter-repo ลบ secret.txt ออกจากทุก commit แล้ว force push"
# ทำแบบ 'ถูกต้องตามคู่มือ': clone ใหม่ (filter-repo ต้องการ fresh clone), รัน, แล้ว push ทับ
# ใส่ commit ลับกลับเข้า main ก่อน เพื่อให้ filter-repo มีอะไรให้ลบจริง
git -C server.git update-ref refs/heads/main "$SECRET_COMMIT"
git clone -q "$URL" alice2 2>/dev/null
cd alice2
git filter-repo --quiet --force --invert-paths --path secret.txt
git remote add origin "$URL"                       # filter-repo ลบ remote ทิ้งให้กันพลาด
git push -q --force origin main
cd ..
say "main หลัง filter-repo:"
git -C server.git log --oneline main | sed 's/^/     /'
say "มี commit ไหนใน main ที่ยังมี secret.txt: $(git -C server.git log --oneline main -- secret.txt | wc -l | tr -d ' ') commit"
echo
check server.git "$SECRET_COMMIT" "commit ลับเดิม ยังอยู่บน server"
check server.git "$SECRET_BLOB"   "blob secret.txt ยังอยู่บน server"
say "refs/pull/1/head ยังชี้ที่: $(git -C server.git rev-parse --short refs/pull/1/head)  (= commit ลับ)"

# ======================================================================
hr "3. คนนอกที่ไม่เคย clone ดึง commit ลับด้วย SHA ได้ไหม"
say "3a) ผ่าน ref ของ PR ที่ยังค้างอยู่:"
rm -rf outsider; git init -q outsider
git -C outsider fetch -q "$URL" refs/pull/1/head
say "   fetch refs/pull/1/head ได้ -> secret.txt = $(git -C outsider show FETCH_HEAD:secret.txt)"

say "3b) ลบ ref ของ PR ทิ้ง ให้ commit ลับไม่มีอะไรชี้แล้ว (dangling) แล้วลองดึงด้วย SHA:"
git -C server.git update-ref -d refs/pull/1/head
say "   (server เป็น Git ธรรมดา config default ทั้งหมด ไม่ได้เปิด uploadpack.allowAnySHA1InWant)"
can_fetch "$SECRET_COMMIT" 0   # protocol เก่า: เช็คว่า want ต้องเป็น ref ที่ประกาศไว้
can_fetch "$SECRET_COMMIT" 2   # protocol v2 (default ตั้งแต่ Git 2.26)
say "   => ด้วย protocol v2 ที่เป็นค่า default ปัจจุบัน แค่รู้ SHA ก็ดึง object ที่ยังไม่ถูก gc ได้"

# ======================================================================
hr "4. gc แบบปกติบน server ลบให้ไหม"
git -C server.git gc -q
check server.git "$SECRET_BLOB" "หลัง 'git gc' ธรรมดา (unreachable object ถูกเก็บไว้อีก 2 สัปดาห์ตาม gc.pruneExpire)"
git -C server.git gc -q --prune=now
check server.git "$SECRET_BLOB" "หลัง 'git gc --prune=now' (reflog ฝั่ง server ยังอ้างถึงอยู่)"
say "reflog ของ main บน server ยังจำ commit ลับไว้:"
git -C server.git reflog show main | grep -F "${SECRET_COMMIT:0:7}" | sed 's/^/     /' || true

# ======================================================================
hr "5. สิ่งเดียวที่ลบได้จริง: expire reflog + gc --prune=now ฝั่ง server"
say "(บน host จริงคือสิ่งที่ GitHub/Bitbucket Support ทำให้ หรือ GitLab 'Remove blobs')"
git -C server.git reflog expire --expire=now --all
git -C server.git gc -q --prune=now
check server.git "$SECRET_COMMIT" "commit ลับบน server"
check server.git "$SECRET_BLOB"   "blob secret.txt บน server"
can_fetch "$SECRET_COMMIT" 2
echo
check bob   "$SECRET_BLOB" "แต่ใน clone ของ bob (ไม่มีใครตามไปลบให้ได้)"
check alice  "$SECRET_BLOB" "และใน repo เดิมของ alice เอง (reflog ในเครื่อง)"
say "bob ยังอ่านได้: $(git -C bob show "$SECRET_COMMIT":secret.txt)"

hr "สรุป"
cat <<'EOF'
   - rebase/reset + force push : ย้ายแค่ branch, object เดิมยังอยู่บน server
   - filter-repo + force push  : เขียน history ใหม่, แต่ object เดิมยังอยู่บน server
   - ref ที่ server สร้างเอง (PR/MR) force push ทับไม่ได้ และทำให้ object ยัง reachable
   - git gc ธรรมดาไม่ลบ (grace period + reflog)  ต้อง expire reflog + gc --prune=now ฝั่ง server
   - clone/fork/mirror ที่คนอื่นดึงไปแล้ว ไม่มีทางลบ  =>  rotate secret ก่อนเสมอ
EOF
