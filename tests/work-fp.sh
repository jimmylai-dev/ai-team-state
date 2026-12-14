#!/usr/bin/env bash
# tests/work-fp.sh — bin/_lib.sh work_fp（工作區指紋）的測試
#
#   bash tests/work-fp.sh
#
# 在暫存目錄建 git repo 與 env 檔，不碰正式的團隊資料。
# 「會讀 stdin 的 git」模擬 WSL 呼叫 git.exe：Windows 執行檔會讀走 stdin，
# work_fp 若沒有替 hash-object 關掉 stdin，while 迴圈剩下的未追蹤檔名會被吃掉。

set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(cd -P "$(mktemp -d "${TMPDIR:-/tmp}/work-fp.XXXXXX")" && pwd)"
trap 'rm -rf "${T:?}"' EXIT

pass=0 fail=0
ok()  { pass=$((pass + 1)); echo "  ok    $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL  $1"; }
ne()  { if [ "$2" != "$3" ]; then ok "$1"; else bad "$1：兩次指紋都是 $2"; fi; }

unset TEAM_WS GIT_DIR GIT_WORK_TREE GIT_CONFIG_COUNT
mkdir -p "$T/state" "$T/proj"
printf 'TEAM_STATE="%s"\nPROJ_ROOT="%s"\nTMUX_SESSION="work-fp-test"\n' "$T/state" "$T" > "$T/team.env"

P="$T/proj"
git -C "$P" init -q
git -C "$P" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m base
base="$(git -C "$P" rev-parse HEAD)"
printf 'a\n' > "$P/a.txt"
printf 'b\n' > "$P/b.txt"
printf 'c\n' > "$P/c.txt"

fp() {   # fp <模式>：plain＝直接用 git；eat＝git 先讀光 stdin（模擬 git.exe）
  # stdin 接 /dev/null：eat 模式在迴圈外也會讀 stdin，直接在終端機跑會停在等輸入
  (
    export TEAM_ENV="$T/team.env"
    # shellcheck source=/dev/null
    . "$ROOT/bin/_lib.sh"
    set +e
    if [ "$1" = eat ]; then
      proj_git() { local cwd="$1"; shift; cat >/dev/null; git -C "$cwd" "$@"; }
    else
      proj_git() { local cwd="$1"; shift; git -C "$cwd" "$@"; }
    fi
    work_fp "$P" "$base"
  ) </dev/null
}

echo "work_fp"
for mode in plain eat; do
  before="$(fp "$mode")"
  printf 'c2\n' > "$P/c.txt"   # 改最後一個未追蹤檔
  after="$(fp "$mode")"
  ne "[$mode] 改最後一個未追蹤檔，指紋要變" "$before" "$after"
  printf 'c\n' > "$P/c.txt"
done

echo
echo "bin/event：Windows 磁碟上的專案用不了 git.exe 時拒絕寫 DONE"
# 需要 WSL 且框架本身在 /mnt/<碟>/（拿框架 repo 當專案）；WIN_GIT_BIN 指向不存在的檔案＝模擬沙箱擋掉 git.exe
case "$ROOT" in
  /mnt/[a-z]/*)
    if command -v wslpath >/dev/null 2>&1; then
      mkdir -p "$T/state/tasks"
      : > "$T/state/EVENTS.log"
      printf '| 專案 cwd | `%s` |\n\n- base commit：`%s`\n' "$ROOT" "$(git -C "$ROOT" rev-parse HEAD)" > "$T/state/tasks/x-s.md"
      ev() { TEAM_ENV="$T/team.env" "$ROOT/bin/event" DONE x-rd x s - 測試 >"$T/ev.out" 2>&1; }
      if WIN_GIT_BIN=/nonexistent ev; then bad "git.exe 不可用時應拒絕"; else ok "git.exe 不可用時拒絕"; fi
      if grep -q "需 lead 在沙箱外代寫 DONE" "$T/ev.out"; then ok "拒絕時提示改寫 BLOCKED"; else bad "拒絕時應提示改寫 BLOCKED：$(cat "$T/ev.out")"; fi
      if [ -s "$T/state/EVENTS.log" ]; then bad "拒絕時不應寫入 EVENTS.log"; else ok "拒絕時不寫入 EVENTS.log"; fi
      if WIN_GIT_BIN=/nonexistent WIN_GIT=0 ev && grep -q " fp=[0-9a-f]\{12\}$" "$T/state/EVENTS.log"; then
        ok "WIN_GIT=0 時照舊用 WSL 的 git 算指紋"
      else
        bad "WIN_GIT=0 時應照舊寫 DONE 與 fp：$(cat "$T/ev.out")"
      fi
      if command -v git.exe >/dev/null 2>&1; then
        if ev; then ok "git.exe 可用時照常寫 DONE"; else bad "git.exe 可用時應照常寫 DONE：$(cat "$T/ev.out")"; fi
      else
        echo "  skip  找不到 git.exe"
      fi
    else
      echo "  skip  不在 WSL"
    fi ;;
  *) echo "  skip  框架不在 /mnt/<碟>/" ;;
esac

echo
echo "通過 ${pass}、失敗 $fail"
[ "$fail" -eq 0 ]
