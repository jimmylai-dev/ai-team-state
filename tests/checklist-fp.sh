#!/usr/bin/env bash
# tests/checklist-fp.sh — 驗收清單 hash（checklist_fp、bin/review 的 cl=、bin/fingerprint 的比對）測試
#
#   bash tests/checklist-fp.sh
#
# 用暫存的 TEAM_ENV／TEAM_STATE／專案與假的 codex，經 bin/event、bin/review、bin/fingerprint 的真實路徑執行。
# 不呼叫真的引擎，不碰正式的團隊資料；viewer pane 開在自己的 tmux socket，結束時只關自己的 session。

set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(cd -P "$(mktemp -d "${TMPDIR:-/tmp}/checklist-fp.XXXXXX")" && pwd)"
SOCK="cl-test-$$"
cleanup() {
  TMUX_TMPDIR="$T/tmux" tmux -L "$SOCK" kill-session -t =cl-test 2>/dev/null
  rm -rf "${T:?}"
}
trap cleanup EXIT

pass=0 fail=0
ok()  { pass=$((pass + 1)); echo "  ok    $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL  $1"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1：預期「$3」，實際「$2」"; fi; }
ne()  { if [ "$2" != "$3" ]; then ok "$1"; else bad "$1：不該等於「$3」"; fi; }
has() { if grep -qF -- "$2" "$3" 2>/dev/null; then ok "$1"; else bad "$1：$3 沒有「$2」"; fi; }

unset TEAM_WS TEAM_ROOT TEAM_STATE PROJ_ROOT LOGS EVENTS TMUX_SESSION TMUX_SESSION_BASE _AITS_WS_DERIVED
unset REVIEW_ENGINE GIT_DIR GIT_WORK_TREE TMUX
export TEAM_ENV="$T/team.env" VIEWER_LINGER=0 TMUX_TMPDIR="$T/tmux" T
STATE="$T/state"
mkdir -p "$TMUX_TMPDIR" "$T/proj" "$T/bin" "$STATE/tasks" "$STATE/handoff" "$STATE/roles"

# 假 codex：報告含表頭「驗收清單 hash」列（值故意寫錯，看腳本會不會蓋掉）；
# 設了 CHANGE_TASK 就在審查期間改那份任務書的第 1 項預期結果
cat > "$T/bin/codex" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
  if [ "$1" = -o ]; then
    printf '# 審查\n\n| 項目 | 內容 |\n|---|---|\n| 驗收清單 hash | 000000000000 |\n\nRESULT: PASS 0 Blocker 0 Major 0 Minor\n' > "$2"
  fi
  shift
done
if [ -n "${CHANGE_TASK:-}" ]; then
  sed 's/回傳新 token/回傳新 token 與到期時間/' "$CHANGE_TASK" > "$CHANGE_TASK.tmp" && mv "$CHANGE_TASK.tmp" "$CHANGE_TASK"
fi
exit 0
EOF
chmod +x "$T/bin/codex"
cat > "$TEAM_ENV" <<EOF
TEAM_STATE="$STATE"
PROJ_ROOT="$T/proj"
TMUX_SESSION="cl-test"
TMUX_SOCKET="$SOCK"
CODEX_BIN="$T/bin/codex"
EOF

git init -q "$T/proj/api"
echo one > "$T/proj/api/a.txt"
git -C "$T/proj/api" add a.txt
git -C "$T/proj/api" -c user.name=t -c user.email=t@example.com commit -q -m first
base="$(git -C "$T/proj/api" rev-parse HEAD)"
echo two > "$T/proj/api/a.txt"
echo role > "$STATE/roles/api-rd.md"

# new_task <slug> [有清單=1]：任務書、handoff、rd 的 DONE
new_task() {
  local f="$STATE/tasks/api-$1.md"
  {
    printf '# 任務書\n\n| 專案 cwd | `%s` |\n- base commit：`%s`\n\n## 目標與驗收清單\n\n' "$T/proj/api" "$base"
    if [ "${2:-1}" = 1 ]; then
      cat <<'EOF'
### 驗收清單

lead 派工時寫好。

| # | 驗收項目與預期結果 | 誰驗 | 證據 | 結果（lead 結案時填） |
|---|---|---|---|---|
| 1 | 逾時後呼叫 `refreshToken()` 回傳新 token | verify | 單元測試 `AuthTest#refresh` | |
| 2 | 參數 `a\|b` 都接受 | review | diff | |

- 誰驗：verify、review、lead、使用者。

EOF
    fi
    printf '## 涉及資料\n\n| 欄位 | 說明 |\n|---|---|\n| x | 不屬於清單 |\n'
  } > "$f"
  echo handoff > "$STATE/handoff/api-rd-$1.md"
  "$ROOT/bin/event" DONE api-rd api "$1" "handoff/api-rd-$1.md" done >/dev/null
}
review() { "$ROOT/bin/review" api api "$1" fake-model high >"$T/out" 2>&1; rc=$?; }
fingerprint() { "$ROOT/bin/fingerprint" api "$1" >"$T/fp.out" 2>&1; rc=$?; }
clfp() { ( . "$ROOT/bin/_lib.sh"; checklist_fp "$1" ); }
edit() { sed "$1" "$2" > "$2.tmp" && mv "$2.tmp" "$2"; }

# ---- checklist_fp 本身 ----
echo "checklist_fp"
new_task calc
task="$STATE/tasks/api-calc.md"
c0="$(clfp "$task")"
if printf '%s' "$c0" | grep -Eq '^[0-9a-f]{12}$'; then ok "12 碼 hex"; else bad "12 碼 hex：$c0"; fi
cp "$task" "$T/t1"
edit 's/^| 1 | \(.*\) | |$/| 1 | \1 | ✅ 做到，見 verify 報告 |/' "$T/t1"
edit 's/^| 2 | \(.*\) | |$/| 2 | \1 | ✅ 做到 \\| 也看過 |/' "$T/t1"
has "改結果欄的前提：結果欄真的改了" "✅ 做到，見 verify 報告" "$T/t1"
eq "只改結果欄（含 \\|）：cl 不變" "$(clfp "$T/t1")" "$c0"
cp "$task" "$T/t2"
edit 's/^| 1 | 逾時後/|   1   |   逾時後/; s/| verify |/|  verify   |/' "$T/t2"
eq "只改空白：cl 不變" "$(clfp "$T/t2")" "$c0"
cp "$task" "$T/t3"
edit 's/回傳新 token/回傳新 token 與到期時間/' "$T/t3"
ne "改預期結果：cl 改變" "$(clfp "$T/t3")" "$c0"
cp "$task" "$T/t4"
edit 's/單元測試 `AuthTest#refresh`/單元測試 `AuthTest#refresh2`/' "$T/t4"
ne "改證據欄：cl 改變（D2）" "$(clfp "$T/t4")" "$c0"
cp "$task" "$T/t5"
edit 's/| 2 | 參數 `a\\|b` 都接受 | review |/| 2 | 參數 `a\\|b` 都接受 | lead |/' "$T/t5"
ne "改誰驗：cl 改變" "$(clfp "$T/t5")" "$c0"
cp "$task" "$T/t6"
edit 's/^| x | 不屬於清單 |/| x | 清單之外的表也改了 |/; s/^- 誰驗：.*/- 說明改了/' "$T/t6"
eq "清單之外的表格與說明：不影響 cl" "$(clfp "$T/t6")" "$c0"
new_task none 0
eq "沒有驗收清單：none" "$(clfp "$STATE/tasks/api-none.md")" none

# ---- bin/review 記下 cl= ----
echo "bin/review"
review calc
eq "review 成功" "$rc" 0
line="$(grep ' DONE review-rd api calc ' "$STATE/EVENTS.log" | tail -1)"
case "$line" in *" cl=$c0") ok "DONE 事件結尾是 cl=$c0" ;; *) bad "DONE 事件沒有 cl=${c0}：$line" ;; esac
report="$STATE/handoff/review-api-calc.md"
has "報告表頭的清單 hash 由腳本填入" "| 驗收清單 hash | \`$c0\`（bin/review 填入） |" "$report"
if grep -q 000000000000 "$report"; then bad "reviewer 寫的值沒被蓋掉"; else ok "reviewer 寫的值被蓋掉"; fi
eq "RESULT 仍是最後一行" "$(tail -1 "$report")" "RESULT: PASS 0 Blocker 0 Major 0 Minor"

# ---- bin/fingerprint ----
echo "bin/fingerprint"
fingerprint calc
eq "review 後未改：exit 0" "$rc" 0
has "印出清單 hash 比對" "checklist  $c0 / review $c0" "$T/fp.out"
edit 's/^| 1 | \(.*\) | |$/| 1 | \1 | ✅ 做到，見 verify 報告 |/' "$task"
fingerprint calc
eq "只填結果欄：仍 exit 0" "$rc" 0
edit 's/回傳新 token/回傳新 token 與到期時間/' "$task"
fingerprint calc
eq "review 後改了預期結果：exit 1" "$rc" 1
has "MISMATCH 寫明原因" "MISMATCH：驗收清單在 review 之後改過，要重新 review" "$T/fp.out"

# D1：review 事件沒有 cl=（記清單 hash 之前的舊 review）→ 只警告，不擋
fp_now="$(sed -n 's/.* fp=\([0-9a-f]\{12\}\).*/\1/p' <<<"$line")"
"$ROOT/bin/event" DONE review-rd api calc handoff/review-api-calc.md "PASS 0 Blocker 0 Major 0 Minor fp=$fp_now" >/dev/null
fingerprint calc
eq "review 事件沒有 cl=：exit 0（D1）" "$rc" 0
has "review 事件沒有 cl=：印警告" "警告：review 事件沒有 cl=" "$T/fp.out"
has "review 事件沒有 cl=：review 欄印（無）" "checklist  $(clfp "$task") / review （無）" "$T/fp.out"

# 沒有驗收清單：cl=none，不擋
new_task none2 0
review none2
eq "沒有清單的 review 成功" "$rc" 0
case "$(grep ' DONE review-rd api none2 ' "$STATE/EVENTS.log" | tail -1)" in
  *" cl=none") ok "DONE 事件帶 cl=none" ;; *) bad "DONE 事件沒帶 cl=none" ;; esac
fingerprint none2
eq "沒有清單：exit 0" "$rc" 0
has "沒有清單：印 none / none" "checklist  none / review none" "$T/fp.out"

# ---- 審查期間改了清單 → BLOCKED ----
echo "審查期間改清單"
new_task mid
CHANGE_TASK="$STATE/tasks/api-mid.md" review mid
eq "審查期間改清單：exit 1" "$rc" 1
has "寫 BLOCKED 並說明原因" "審查期間任務書的驗收清單有變動" "$STATE/EVENTS.log"
if grep -q ' DONE review-rd api mid ' "$STATE/EVENTS.log"; then bad "不該寫 DONE"; else ok "沒有寫 DONE"; fi

echo
echo "通過 ${pass}，失敗 ${fail}"
[ "$fail" -eq 0 ]
