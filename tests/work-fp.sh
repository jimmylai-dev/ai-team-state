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
  )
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
echo "通過 $pass、失敗 $fail"
[ "$fail" -eq 0 ]
