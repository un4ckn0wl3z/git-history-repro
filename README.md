# repro: ลบ commit / filter-repo แล้ว force push ข้อมูลไม่ได้หายจาก server

repro นี้พิสูจน์ว่าการแก้ history ฝั่งเราแล้ว force push ทำได้แค่ย้าย branch
ส่วน commit และไฟล์ลับเดิมยังอยู่บน server ยังถูกดึงไปได้ และยังอยู่ใน clone ของคนอื่น

ใช้ bare repo ในเครื่องแทน server จึงไม่ต้องมี network หรือบัญชี GitHub
Git host ทุกเจ้า (GitHub, GitLab, Bitbucket, Gitea) ก็เก็บ repo บน disk เป็น bare repo แบบเดียวกันนี้

## สิ่งที่ต้องมี

- Git 2.26 ขึ้นไป (ทดสอบแล้วกับ 2.43)
- [git-filter-repo](https://github.com/newren/git-filter-repo)

```bash
pip install git-filter-repo
```

(หรือ `brew install git-filter-repo` / `apt install git-filter-repo`)

## วิธีรัน

```bash
./repro.sh
```

สคริปต์สร้างทุกอย่างไว้ในโฟลเดอร์ `work/` (ลบทิ้งแล้วสร้างใหม่ทุกครั้งที่รัน) ไม่แตะ config ของ Git ในเครื่อง
เพราะตั้ง `GIT_CONFIG_GLOBAL=/dev/null` ไว้ ถ้าจะให้สร้างไว้ที่อื่นก็ใส่ path ต่อท้ายได้ เช่น `./repro.sh /tmp/repro`

## สคริปต์ทำอะไรบ้าง

| ขั้น | ทำอะไร | ผลที่ได้ |
|---|---|---|
| 0 | สร้าง `server.git` (bare) ให้ alice commit `secret.txt` แล้ว push จากนั้นให้ bob clone ไป และสร้าง `refs/pull/1/head` ชี้ไปที่ commit ลับ เพื่อจำลอง PR | |
| 1 | alice ตัด commit ลับออกด้วย `rebase --onto` แล้ว `push --force` | `main` ไม่มี `secret.txt` แล้ว **แต่ commit และ blob ยังอยู่บน server** และใน clone ของ bob |
| 2 | ทำตามคู่มือ: clone ใหม่ รัน `git filter-repo --invert-paths --path secret.txt` แล้ว force push | history ใหม่ไม่มี `secret.txt` เลยสักที่ **แต่ object เดิมยังอยู่บน server** และ `refs/pull/1/head` ยังชี้ไปที่ commit ลับ |
| 3a | คนนอกที่ไม่เคย clone มาก่อน fetch `refs/pull/1/head` | ได้ secret ออกมา (ref ของ PR สร้างฝั่ง server เจ้าของ repo จึง force push ทับไม่ได้) |
| 3b | ลบ ref ของ PR ทิ้งจน commit ลับไม่มีอะไรชี้อยู่ (dangling) แล้วให้คนนอก fetch ด้วย SHA ตรง ๆ | protocol v0: **ถูกปฏิเสธ**, protocol v2 (ค่า default): **ดึงได้** |
| 4 | รัน `git gc` และ `git gc --prune=now` บน server | **ยังอยู่ทั้งสองแบบ** เพราะ reflog ฝั่ง server ยังอ้างถึงอยู่ (และ `gc` ธรรมดามี grace period 2 สัปดาห์) |
| 5 | `git reflog expire --expire=now --all && git gc --prune=now` บน server | หายจาก server แล้ว fetch ด้วย SHA ไม่ได้อีก **แต่ clone ของ bob และ repo ในเครื่องของ alice ยังมีอยู่** |

ตัวอย่างผลลัพธ์ (ตัดมาบางส่วน):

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

SHA จะเปลี่ยนไปทุกครั้งที่รัน เพราะ commit มีเวลาจริงอยู่ในนั้น

## ลองดูเองทีละคำสั่ง

หลังรันสคริปต์แล้ว ใช้ `work/` ลองต่อเองได้ ตัวอย่างเช่น

```bash
cd work
```

หา SHA ของ commit ลับจาก clone ของ bob:

```bash
SHA=$(git -C bob log --format=%H -1 -- secret.txt); echo $SHA
```

อ่านไฟล์ลับจาก clone ของ bob (ตอนนี้ server ถูก gc ไปแล้ว แต่ bob ยังมีอยู่):

```bash
git -C bob show $SHA:secret.txt
```

ดู object ที่ไม่มี ref ชี้ใน repo ของ alice:

```bash
git -C alice fsck --unreachable --no-reflogs
```

ถ้าจะดูขั้นไหนให้ละเอียด ให้ใส่ `exit` ไว้ใน `repro.sh` ตรงจุดที่ต้องการแล้วรันใหม่
จากนั้นใช้ `git -C work/server.git cat-file -p <sha>`, `git -C work/server.git for-each-ref` หรือ
`git -C work/server.git reflog show main` ดูสถานะของ server ได้

## ข้อสังเกตจากผลที่ได้

1. **force push ไม่ได้ลบอะไรเลย** แค่ย้าย `refs/heads/main` ไปชี้ commit อื่น
   object เดิมยังอยู่ในฐานข้อมูล object ของ server ทุกตัว
2. **filter-repo ทำงานในเครื่องเราเท่านั้น** ได้ history ใหม่ที่สะอาด แต่ push ขึ้นไปก็เป็นแค่การเพิ่ม object ใหม่และย้าย ref
   ไม่ได้สั่งให้ server ลบ object เก่า
3. **ref ที่ server สร้างเอง** เช่น `refs/pull/*` (GitHub, Gitea) และ `refs/merge-requests/*` (GitLab)
   ทำให้ commit ลับยัง reachable อยู่ ทำให้ `gc` ลบไม่ได้ และเจ้าของ repo push ทับเองไม่ได้
4. **ไม่ต้องมี ref ก็ดึงได้** ถ้า server ยังไม่ได้ gc และ client ใช้ protocol v2 (default ตั้งแต่ Git 2.26)
   แค่รู้ SHA ก็ fetch commit ที่ dangling อยู่ได้ แม้ server จะไม่ได้เปิด `uploadpack.allowAnySHA1InWant`
   ส่วน protocol v0 ถึงจะเช็คว่าต้องเป็น ref ที่ประกาศไว้ (ผลนี้ทดสอบกับ Git 2.43)
5. **`gc` ธรรมดาไม่พอ** reflog ฝั่ง server ยังอ้างถึง object อยู่ และ object ที่ไม่มีอะไรอ้างถึงก็ยังถูกเก็บไว้อีก 2 สัปดาห์
   ต้อง expire reflog และ `gc --prune=now` ฝั่ง server ซึ่งบน hosted service ผู้ใช้ทำเองไม่ได้
   (GitHub/Bitbucket ต้องให้ Support ทำ ส่วน GitLab ใช้เมนู Remove blobs)
6. **clone ที่คนอื่นดึงไปแล้วไม่มีทางลบได้** แม้ server จะสะอาดแล้ว bob ก็ยังอ่าน secret ได้
   fork, mirror และ CI cache ก็เป็นแบบเดียวกัน

**สรุป:** secret ที่ push ไปแล้วให้ถือว่ารั่วไปแล้ว ต้อง rotate ก่อนเสมอ การเขียน history ใหม่เป็นแค่การเก็บกวาดตามหลัง

## ลองกับ GitHub จริง (ถ้าอยากลอง)

ใช้ repo ทิ้งได้และใช้ค่าปลอมเท่านั้น อย่าใช้ secret จริง

1. สร้าง repo ใหม่บน GitHub แล้ว push commit ที่มีไฟล์ปลอม เช่น `secret.txt` จดเลข SHA ไว้
2. ลบ commit นั้นด้วย `git reset --hard HEAD~1` แล้ว `git push --force`
3. เปิด `https://github.com/<owner>/<repo>/commit/<SHA>` จะยังเห็น commit อยู่
   (GitHub จะแสดงแถบเตือนว่า commit นี้ไม่ได้อยู่ใน branch ใดของ repo)
4. ถ้าเคยเปิด PR จาก commit นั้นไว้ ก็ลอง `git fetch origin pull/<N>/head` จะยังได้ commit เดิมกลับมา
