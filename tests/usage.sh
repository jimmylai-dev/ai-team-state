#!/usr/bin/env bash
# tests/usage.sh — bin/usage（任務的 token 用量）測試
#
#   bash tests/usage.sh
#
# 用暫存的 HOME／TEAM_ENV／TEAM_STATE，放假的 codex rollout、claude session、agy transcript 與 EVENTS.log，
# 經 bin/usage 的真實路徑執行。不呼叫任何引擎，不碰正式的團隊資料與使用者的 session 檔。
# TZ 設成 UTC，EVENTS.log 的本機時間就和 session 檔的 UTC 時間相同，方便對分輪的邊界。

set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(cd -P "$(mktemp -d "${TMPDIR:-/tmp}/usage-test.XXXXXX")" && pwd)"
trap 'rm -rf "${T:?}"' EXIT

pass=0 fail=0
ok()  { pass=$((pass + 1)); echo "  ok    $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL  $1"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1：預期「$3」，實際「$2」"; fi; }
has() { if grep -qF -- "$2" "$3" 2>/dev/null; then ok "$1"; else bad "$1：$3 沒有「$2」"; fi; }
hasnt() { if grep -qF -- "$2" "$3" 2>/dev/null; then bad "$1：$3 不該有「$2」"; else ok "$1"; fi; }

unset TEAM_WS TEAM_ROOT TEAM_STATE PROJ_ROOT LOGS EVENTS TMUX_SESSION TMUX_SESSION_BASE _AITS_WS_DERIVED
unset CODEX_HOME CLAUDE_CONFIG_DIR
export HOME="$T/home" TEAM_ENV="$T/team.env" TZ=UTC
STATE="$T/state"
CWD="$T/proj/api"
mkdir -p "$HOME" "$CWD" "$STATE/tasks/done" "$STATE/handoff"
printf 'TEAM_STATE="%s"\nPROJ_ROOT="%s"\n' "$STATE" "$T/proj" > "$TEAM_ENV"

# 任務書：t1 是本任務；t2 是另一個任務；t1-fix1 是退回說明檔（沒有 slug 列）
task() {   # task <路徑> <slug>
  cat > "$1" <<EOF
# 任務書：api-$2

## 基本資訊

| 項目 | 內容 |
|------|------|
| 專案 cwd | \`$CWD\` |
| slug | \`$2\` |

## 目標與驗收清單

| # | 驗收項目 | 誰驗 | 證據 | 結果 |
|---|---|---|---|---|
| 1 | 做到 | verify | 測試 | ✅ |

## 回報（EVENTS.log）

完成後寫 DONE。
EOF
}
task "$STATE/tasks/api-t1.md" t1
task "$STATE/tasks/api-t2.md" t2
printf '# 退回修正第 1 輪：api-t1\n\n照 review 修。\n' > "$STATE/tasks/api-t1-fix1.md"
T1="$STATE/tasks/api-t1.md"
SPAWN1="請先閱讀 role。
讀完後接著讀任務書 $T1 並依指示執行。"

cat > "$STATE/EVENTS.log" <<EOF
2026-12-14 09:59:00 DONE api-rd@ws api t0 handoff/api-rd-t0.md 上一個任務 fp=000000000000
2026-12-14 10:00:10 START api-rd@ws api t1 - 已讀任務書，開始
2026-12-14 10:05:00 DONE api-rd@ws api t1 handoff/api-rd-t1.md 第一次交件 fp=111111111111
2026-12-14 10:10:00 DONE review-rd@ws api t1 handoff/review-api-t1.md FAIL 1 Blocker 0 Major 0 Minor fp=111111111111 cl=none model=gpt-6.3-astra tok=1000000/2000000/0/100000
2026-12-14 10:12:00 DONE logic-rd@ws - t1 handoff/logic-t1.md 問題 1 成立 model=opus tok=1/2/-/3
2026-12-14 10:25:00 DONE api-rd@ws api t1 handoff/api-rd-t1.md 修正 fp=222222222222
2026-12-14 10:27:30 DONE review-rd@ws api t1 handoff/review-api-t1.md PASS 0 Blocker 0 Major 0 Minor fp=222222222222 cl=none
2026-12-14 10:28:00 BLOCKED review-rd@ws api t1 - 審查期間工作區有變動
2026-12-14 10:29:00 DONE review-rd@ws api t1 handoff/review-api-t1.md PASS 0 Blocker 0 Major 0 Minor fp=222222222222 cl=none tok=total:5000
2026-12-14 10:30:00 DONE review-rd@ws web t1 handoff/review-web-t1.md PASS 0 Blocker 0 Major 0 Minor fp=333333333333 cl=none tok=9/9/9/9
EOF

# ---- codex：累計值換成每段的差；退回說明檔不切；送進 t2 之後不算 ----
tc() { echo "{\"timestamp\":\"$1\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":$2,\"cached_input_tokens\":$3,\"cache_write_input_tokens\":0,\"output_tokens\":$4}}}}"; }
umsg() { python3 -I -c 'import json, sys; print(json.dumps({"timestamp": sys.argv[1], "type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": sys.argv[2]}]}}, ensure_ascii=False))' "$1" "$2"; }
D="$HOME/.codex/sessions/2026/12/14"
mkdir -p "$D"
{
  echo '{"timestamp":"2026-12-14T10:00:00Z","type":"session_meta","payload":{"id":"c0dex111-aaaa","cwd":"'"$CWD"'"}}'
  echo '{"timestamp":"2026-12-14T10:00:00Z","type":"turn_context","payload":{"model":"gpt-6.2-sol"}}'
  umsg 2026-12-14T10:00:00Z "<environment_context>cwd</environment_context>"
  umsg 2026-12-14T10:00:01Z "$SPAWN1"
  tc 2026-12-14T10:01:00Z 100 40 10
  echo 'not json'
  echo '{"timestamp":"2026-12-14T10:01:30Z","type":"event_msg","payload":{"type":"token_count","info":null}}'
  tc 2026-12-14T10:06:00Z 300 200 30
  tc 2026-12-14T10:20:00Z 500 300 50
  umsg 2026-12-14T10:30:00Z "請讀 $STATE/tasks/api-t1-fix1.md 並依指示執行。"
  tc 2026-12-14T10:31:00Z 600 350 60
  umsg 2026-12-14T10:40:00Z "請讀 $STATE/tasks/api-t2.md 並依指示執行。"
  tc 2026-12-14T10:41:00Z 900 400 90
} > "$D/rollout-2026-12-14T10-00-00-c0dex111-aaaa.jsonl"
{   # 派給 t2 的 session：不算
  echo '{"timestamp":"2026-12-14T11:00:00Z","type":"session_meta","payload":{"id":"c0dex222-bbbb","cwd":"'"$CWD"'"}}'
  umsg 2026-12-14T11:00:00Z "讀完後接著讀任務書 $STATE/tasks/api-t2.md 並依指示執行。（之前做過 ${T1}）"
  tc 2026-12-14T11:01:00Z 7777 0 77
} > "$D/rollout-2026-12-14T11-00-00-c0dex222-bbbb.jsonl"
{   # 唯讀審查：prompt 寫「任務書：<路徑>」，不是派工 prompt，不算
  echo '{"timestamp":"2026-12-14T10:09:00Z","type":"session_meta","payload":{"id":"c0dex333-cccc","cwd":"'"$CWD"'"}}'
  umsg 2026-12-14T10:09:00Z "- 任務書：$T1"
  tc 2026-12-14T10:09:30Z 8888 0 88
} > "$D/rollout-2026-12-14T10-09-00-c0dex333-cccc.jsonl"

# ---- claude（帳號設定目錄 ~/.claude-sub）：同一則回覆多行取最後一筆；subagents 一起算 ----
CP="$HOME/.claude-sub/projects/$(printf '%s' "$CWD" | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$CP/c1a0de00/subagents"
cu() { echo "{\"timestamp\":\"$1\",\"type\":\"assistant\",\"message\":{\"id\":\"$2\",\"model\":\"$7\",\"usage\":{\"input_tokens\":$3,\"cache_read_input_tokens\":$4,\"cache_creation_input_tokens\":$5,\"output_tokens\":$6,\"cache_creation\":{\"ephemeral_5m_input_tokens\":${8:-0}}}}}"; }
{
  python3 -I -c 'import json, sys; print(json.dumps({"timestamp": "2026-12-14T10:00:30Z", "type": "user", "message": {"role": "user", "content": sys.argv[1]}}, ensure_ascii=False))' "$SPAWN1"
  cu 2026-12-14T10:02:00Z msgA 3 1000 500 1 claude-opus-5-5
  cu 2026-12-14T10:02:01Z msgA 3 1000 500 7 claude-opus-5-5 200
  cu 2026-12-14T10:21:00Z msgB 2 2000 100 50 claude-opus-5-5
} > "$CP/c1a0de00.jsonl"
cu 2026-12-14T10:22:00Z msgC 5 300 0 9 claude-haiku-5-5 > "$CP/c1a0de00/subagents/agent-1.jsonl"

# ---- agy：PLANNER_RESPONSE 逐步加總；模型去掉 effort 後綴 ----
A="$HOME/.gemini/antigravity-cli/brain/a9y00000/.system_generated/logs"
mkdir -p "$A"
python3 -I - "$A/transcript_full.jsonl" "$SPAWN1" <<'EOF'
import json, sys
rows = [
    {"step_index": 0, "type": "USER_INPUT", "created_at": "2026-12-14T10:01:00Z", "content": "<USER_REQUEST>\n" + sys.argv[2]},
    {"step_index": 1, "type": "PLANNER_RESPONSE", "created_at": "2026-12-14T10:03:00Z", "model": "gemini-4-neon-high",
     "input_tokens": 1000, "cache_read_tokens": 0, "output_tokens": 40},
    {"step_index": 2, "type": "GENERIC", "created_at": "2026-12-14T10:03:05Z", "content": "tool"},
    {"step_index": 3, "type": "PLANNER_RESPONSE", "created_at": "2026-12-14T10:22:00Z", "model": "gemini-4-neon-high",
     "input_tokens": 200, "cache_read_tokens": 900, "output_tokens": 5},
]
with open(sys.argv[1], "w") as f:
    for r in rows:
        f.write(json.dumps(r, ensure_ascii=False) + "\n")
EOF

echo "bin/usage：各角色、各輪"
"$ROOT/bin/usage" api t1 > "$T/out" 2>&1
eq "成功" "$?" 0
row() { grep -F "| $1 | $2 | $3 |" "$T/out" | sed 's/ | [^|]*session [^|]*|$//; s/ | 事件[^|]*|$//'; }
eq "codex r1" "$(row api-rd r1 codex／gpt-6.2-sol)" "| api-rd | r1 | codex／gpt-6.2-sol | 100 | 200 | 0 | 30 | <\$0.01"
eq "codex r2：退回說明檔不切、送進 t2 之後不算" "$(row api-rd r2 codex／gpt-6.2-sol)" "| api-rd | r2 | codex／gpt-6.2-sol | 150 | 150 | 0 | 30 | <\$0.01"
eq "claude r1：同一則回覆取最後一筆" "$(row api-rd r1 claude／claude-opus-5-5)" "| api-rd | r1 | claude／claude-opus-5-5 | 3 | 1,000 | 500 | 7 | <\$0.01"
eq "claude r2：含 subagents；有沒有單價的模型時金額寫 -" "$(row api-rd r2 claude／claude-opus-5-5)" "| api-rd | r2 | claude／claude-opus-5-5 | 7 | 2,300 | 100 | 59 | -"
eq "agy r1：沒有快取寫入" "$(row api-rd r1 agy／gemini-4-neon)" "| api-rd | r1 | agy／gemini-4-neon | 1,000 | 0 | - | 40 | <\$0.01"
eq "agy r2" "$(row api-rd r2 agy／gemini-4-neon)" "| api-rd | r2 | agy／gemini-4-neon | 200 | 900 | - | 5 | <\$0.01"
eq "review r1：事件的 model= 與 tok=" "$(row review-rd r1 gpt-6.3-astra)" "| review-rd | r1 | gpt-6.3-astra | 1,000,000 | 2,000,000 | 0 | 100,000 | \$12.80"
has "review r2：事件沒有 tok=" "| review-rd | r2 | — | - | - | - | - | - | 事件沒有 tok=" "$T/out"
has "review r3：只有總數" "| review-rd | r3 | — | - | - | - | - | - | 事件 tok=total:5,000（只有總數）" "$T/out"
hasnt "BLOCKED 不算一輪" "| review-rd | r4 |" "$T/out"
hasnt "別的專案同 slug 的 review 不算" "9 | 9 | 9" "$T/out"
eq "logic（proj 寫 -）也算；claude 別名 opus 照 Opus 5.5 計價" "$(row logic-rd r1 opus)" "| logic-rd | r1 | opus | 1 | 2 | - | 3 | <\$0.01"
has "合計：金額不含沒有單價的列" "| **合計** | | | 1,001,461 | 2,004,552 | 600 | 100,174 | \$12.81 | 未計入 lead |" "$T/out"
has "註明沒有單價的模型" "沒有單價的模型：claude-haiku-5-5" "$T/out"
has "註明金額只是參考" "不是實際帳單" "$T/out"
has "合計金額的組成：沒有單價的列不算" "- 合計金額的組成：輸入 \$8.00（62%）、快取讀取 \$0.80（6%）、快取寫入 \$0.00（<1%）、輸出 \$4.00（31%）。" "$T/out"
has "註明只有總數的執行" "另有 codex 唯讀執行只記到總數 5,000" "$T/out"
has "註明 session 被送進另一份任務書" "之後被送進另一份任務書（api-t2）" "$T/out"
hasnt "退回說明檔不算換任務" "api-t1-fix1）" "$T/out"
hasnt "派給 t2 的 session 不算" "7,777" "$T/out"
hasnt "唯讀審查的 session 不算" "8,888" "$T/out"
hasnt "跑完沒有寫回任務書" "## 用量" "$T1"

echo "bin/usage --write：寫進任務書，重跑整節覆寫，不影響驗收清單 hash"
cl_before="$( . "$ROOT/bin/_lib.sh"; checklist_fp "$T1")"
"$ROOT/bin/usage" api t1 --write > "$T/out" 2>&1
eq "--write 成功" "$?" 0
has "寫進「## 用量」" "## 用量" "$T1"
has "表格寫進任務書" "| **合計** | | | 1,001,461 | 2,004,552 | 600 | 100,174 | \$12.81 | 未計入 lead |" "$T1"
"$ROOT/bin/usage" api t1 --write > /dev/null 2>&1
eq "重跑只留一節" "$(grep -c '^## 用量' "$T1")" 1
eq "合計列只有一份" "$(grep -c '^| \*\*合計' "$T1")" 1
has "原本的內容還在" "完成後寫 DONE。" "$T1"
eq "驗收清單 hash 不變" "$( . "$ROOT/bin/_lib.sh"; checklist_fp "$T1")" "$cl_before"
# 「## 用量」不在檔尾時，後面的小節要保留
printf '\n## 附註\n\n留著\n' >> "$T1"
"$ROOT/bin/usage" api t1 --write > /dev/null 2>&1
has "後面的小節保留" "留著" "$T1"
eq "還是只有一節" "$(grep -c '^## 用量' "$T1")" 1

echo "任務書在 tasks/done/、找不到 session、找不到任務書"
task "$STATE/tasks/done/api-t9.md" t9
"$ROOT/bin/usage" api t9 > "$T/out" 2>&1
eq "tasks/done/ 的任務書也找得到" "$?" 0
has "找不到 session 時註明" "找不到 api-rd 的 session" "$T/out"
has "沒有用量的合計" "| **合計** | | | - | - | - | - | - | 未計入 lead |" "$T/out"
"$ROOT/bin/usage" api nope > "$T/out" 2>&1
if [ $? -ne 0 ]; then ok "找不到任務書時非 0 結束"; else bad "找不到任務書應該失敗"; fi
has "說明找不到任務書" "找不到任務書" "$T/out"
"$ROOT/bin/usage" api t1 --bogus > "$T/out" 2>&1
if [ $? -ne 0 ]; then ok "不認得的參數時非 0 結束"; else bad "不認得的參數應該失敗"; fi

echo "API 參考金額：cost() 的單價與快取寫入"
cost() { python3 -I -c 'import importlib.util, sys; sys.dont_write_bytecode = True   # 不在 bin/ 留下 __pycache__
spec = importlib.util.spec_from_file_location("u", sys.argv[1]); u = importlib.util.module_from_spec(spec); spec.loader.exec_module(u)
r = u.cost([None if x == "-" else int(x) for x in sys.argv[3].split("/")], sys.argv[2], int(sys.argv[4]) if len(sys.argv) > 4 else 0)
print("none" if r is None else "%.4f" % r)' "$ROOT/bin/_usage.py" "$@"; }
eq "gpt-6.2-sol：百萬輸入 \$2" "$(cost gpt-6.2-sol 1000000/0/0/0)" 2.0000
eq "gpt-6.3-astra：四欄" "$(cost gpt-6.3-astra 1000000/1000000/1000000/1000000)" 58.4000
eq "claude-opus-5-5：5 分鐘快取寫入 1.25 倍、1 小時 2 倍" "$(cost claude-opus-5-5 0/1000000/1000000/1000000 500000)" 26.7000
eq "gemini-4-neon：沒有快取寫入" "$(cost gemini-4-neon 1000000/1000000/-/1000000)" 18.1500
eq "claude 別名 sonnet" "$(cost sonnet 1000000/0/0/0)" 2.0000
eq "沒有單價的模型" "$(cost fake-model 1/1/1/1)" none

echo "結果：$pass 通過，$fail 失敗"
[ "$fail" -eq 0 ]
