#!/usr/bin/env bash
# tests/ro-sandbox.sh — bin/review、bin/logic 的唯讀沙箱測試
#
#   bash tests/ro-sandbox.sh
#
# 用假引擎（tests/fake-engine）與暫存的 HOME／TEAM_ENV／TEAM_STATE／專案，經 bin/logic、bin/review 的真實路徑執行。
# 有 bwrap 與 pasta 時假引擎跑在真的沙箱裡；沒有時需要沙箱的情境印「略過」，不算通過。
# 不呼叫真的引擎，不碰正式的團隊資料與使用者的 tmux。

set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(cd -P "$(mktemp -d "${TMPDIR:-/tmp}/ro-sandbox.XXXXXX")" && pwd)"
export T
listener=""
cleanup() {
  [ -z "$listener" ] || kill "$listener" 2>/dev/null
  tmux -L "ro-test-$$" kill-session -t =ro-test 2>/dev/null
  rm -rf "${T:?}"
}
trap cleanup EXIT

pass=0 fail=0 skip=0
ok()   { pass=$((pass + 1)); echo "  ok    $1"; }
bad()  { fail=$((fail + 1)); echo "  FAIL  $1"; }
skip() { skip=$((skip + 1)); echo "  略過  $1"; }
eq()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1：預期「$3」，實際「$2」"; fi; }
has()  { if grep -qF -- "$2" "$3" 2>/dev/null; then ok "$1"; else bad "$1：$3 沒有「$2」"; fi; }
hasnt() { if grep -qF -- "$2" "$3" 2>/dev/null; then bad "$1：$3 不該有「$2」"; else ok "$1"; fi; }

# ---- 測試環境：全部在 $T 底下；清掉繼承來的正式設定 ----
unset TEAM_WS TEAM_ROOT TEAM_STATE PROJ_ROOT LOGS EVENTS TMUX_SESSION TMUX_SESSION_BASE _AITS_WS_DERIVED
unset CLAUDE_CONFIG_DIR REVIEW_ENGINE LOGIC_ENGINE AGENT_READ_DIRS CLAUDE_ACCOUNT CLAUDE_ACCOUNT_FILE AGY_HOOKS_FILE
unset XDG_CONFIG_HOME GIT_DIR GIT_WORK_TREE FAKE_FALLBACK FAKE_REPORT RO_GIT_GUARD CHECK_GIT_GUARD
unset CODEX_HOME FAKE_USAGE FAKE_CODEX_USAGE
export HOME="$T/home" TEAM_ENV="$T/team.env" VIEWER_LINGER=0 TMUX_TMPDIR="$T/tmux" RO_GIT_GUARD=0
STATE="$T/state"
touch "$T/host"   # 假引擎靠它分辨自己是不是在主機上
mkdir -p "$HOME/bin" "$HOME/share" "$HOME/.ssh" "$HOME/.config/git" "$TMUX_TMPDIR" "$T/proj" "$T/ref" \
  "$STATE/tasks" "$STATE/handoff" "$STATE/roles"
for e in codex claude agy; do   # 引擎是 symlink，實體在 $HOME 的另一處
  mkdir -p "$HOME/share/$e"
  cp "$ROOT/tests/fake-engine" "$HOME/share/$e/$e"
  chmod +x "$HOME/share/$e/$e"
  ln -s "$HOME/share/$e/$e" "$HOME/bin/$e"
done
cat > "$TEAM_ENV" <<EOF
TEAM_STATE="$STATE"
PROJ_ROOT="\${TEST_PROJ_ROOT:-$T/proj}"
TMUX_SESSION="ro-test"
TMUX_SOCKET="ro-test-$$"
CODEX_BIN="$HOME/bin/codex"
CLAUDE_BIN="$HOME/bin/claude"
AGY_BIN="$HOME/bin/agy"
AGENT_READ_DIRS="\${TEST_READ_DIRS:-$T/ref}"
EOF
echo secret > "$HOME/.ssh/id_fake"
echo secret > "$HOME/.config/git/credentials"
printf '[user]\n\tname = fake-user\n\temail = fake@example.com\n' > "$HOME/.gitconfig"
# 帶進沙箱的環境變數：前幾個要被清掉，GIT_CONFIG_* 要留著
export TMUX="/tmp/fake,1,1" SSH_AUTH_SOCK=/tmp/fake DOCKER_HOST=unix:///tmp/fake XDG_RUNTIME_DIR=/tmp/fake
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.safecrlf GIT_CONFIG_VALUE_0=false

reset_login() {
  mkdir -p "$HOME/.claude" "$HOME/.claude-sub" "$HOME/.gemini/antigravity-cli"
  echo old > "$HOME/.claude/.credentials.json"
  echo old > "$HOME/.claude-sub/.credentials.json"
  echo old > "$HOME/.gemini/antigravity-cli/antigravity-oauth-token"
  for d in .claude .claude-sub .gemini; do echo mine > "$HOME/$d/settings.json"; done
}

git init -q "$T/proj/api"
echo one > "$T/proj/api/a.txt"
git -C "$T/proj/api" add a.txt
git -C "$T/proj/api" commit -q -m first-commit
base="$(git -C "$T/proj/api" rev-parse HEAD)"
echo two > "$T/proj/api/a.txt"

# new_case <slug>：建立 logic 的問題書與 review 需要的檔案、DONE 事件
new_case() {
  echo "問題" > "$STATE/tasks/logic-$1.md"
  printf '| 專案 cwd | `%s` |\n- base commit：`%s`\n' "$T/proj/api" "$base" > "$STATE/tasks/api-$1.md"
  echo handoff > "$STATE/handoff/api-rd-$1.md"
  echo role > "$STATE/roles/api-rd.md"
  "$ROOT/bin/event" DONE api-rd api "$1" "handoff/api-rd-$1.md" done >/dev/null
}
# logic <引擎> <slug> [輪次 目錄...]；review <引擎> <slug>：結束碼在 $rc，畫面輸出在 $T/out
logic()  { local e="$1" s="$2"; shift 2; LOGIC_ENGINE="$e" "$ROOT/bin/logic" api "$s" fake-model high "$@" >"$T/out" 2>&1; rc=$?; }
review() { REVIEW_ENGINE="$1" "$ROOT/bin/review" api api "$2" fake-model high >"$T/out" 2>&1; rc=$?; }
checked() { sed -n "s/^CHECK $2 //p" "$1" 2>/dev/null; }
# 主機上有沒有留下假引擎或試跑寫的檔案
leftovers() {
  { find "$T" -name 'ro-sandbox-test.*' -o -name '.ro-sandbox-probe.*'
    ls -d "$ROOT"/.ro-sandbox-probe.* "$ROOT/ro-sandbox-test.${T##*/}" "/tmp/ro-sandbox-test.${T##*/}"; } 2>/dev/null
}

# ---- codex 的參數與行為不變 ----
echo "codex：參數不變"
new_case codex
logic codex codex
eq "logic 成功" "$rc" 0
cat > "$T/want" <<EOF
ARG exec
ARG -m
ARG fake-model
ARG -c
ARG model_reasoning_effort="high"
ARG -s
ARG read-only
ARG -C
ARG $T/proj/api
ARG -o
ARG $STATE/.logs/logic-codex-r1.out.md
ARG 請先閱讀 $ROOT/roles/logic-rd.md，並全程遵守其中規範。然後執行一次邏輯查核：

- 查核輪次：第 1 問
- 專案：api，專案目錄：$T/proj/api
- 問題書：$STATE/tasks/logic-codex.md
- 專案 role（可供參考專案硬規範）：$STATE/roles/api-rd.md


你在唯讀環境裡，不能寫任何檔案。請依 roles/logic-rd.md 輸出完整報告（含「# logic-codex」與「## 第 1 問」）。
報告請直接作為你的最後一則回覆輸出（完整 Markdown），
最後一行固定為：SUMMARY: <一句話總結各問題結論>
EOF
eq "logic 的完整參數" "$(cat "$T/codex.args")" "$(cat "$T/want")"
review codex codex
eq "review 成功" "$rc" 0
cat > "$T/want" <<EOF
ARG exec
ARG -m
ARG fake-model
ARG -c
ARG model_reasoning_effort="high"
ARG -s
ARG read-only
ARG -C
ARG $T/proj/api
ARG -o
ARG $STATE/.logs/review-api-codex-r1.out.md
ARG 請先閱讀 $ROOT/roles/review-rd.md，並全程遵守其中規範。然後執行一次審查：

- 審查輪次：第 1 輪
- 專案：api，專案目錄：$T/proj/api
- 任務書：$STATE/tasks/api-codex.md（含「派工基準」：base commit 與派工前已存在的改動）
- 開發 agent 的 handoff：$STATE/handoff/api-rd-codex.md
- 專案 role（含專案硬規範）：$STATE/roles/api-rd.md
- 報告格式：$ROOT/templates/handoff-review.md
- 驗收清單 hash：none（bin/review 算的，照抄到報告表頭「驗收清單 hash」列，不用自己算）
- 沒有對應本次工作區的 bin/verify 結果：handoff 裡的編譯與測試結果只是 agent 自述，請寫進「未能審查的部分」


你在唯讀環境裡，不能寫任何檔案。報告請直接作為你的最後一則回覆輸出（完整 Markdown），
最後一行必須是：RESULT: PASS|FAIL <N> Blocker <M> Major <K> Minor
EOF
eq "review 的完整參數" "$(cat "$T/codex.args")" "$(cat "$T/want")"

# ---- review 的 RESULT 解析（codex 不經沙箱，只測解析）----
echo "review：RESULT 解析"
# result_case <slug> <預期寫進事件的結果> <報告內容…>（每個參數一行）
result_case() {
  local s="$1" want="$2"
  shift 2
  new_case "$s"
  printf '%s\n' "$@" > "$T/report.md"
  FAKE_REPORT="$T/report.md" review codex "$s"
  eq "${s}：review 成功" "$rc" 0
  eq "${s}：事件結果" "$(sed -n "s|.* DONE review-rd api $s handoff/review-api-$s.md \(.*\) fp=[0-9a-f]* cl=[0-9a-z]*$|\1|p" "$STATE/EVENTS.log")" "$want"
}
result_case r-pass "PASS 0 Blocker 0 Major 2 Minor" "# 報告" "RESULT: PASS 0 Blocker 0 Major 2 Minor" ""
result_case r-fail "FAIL 1 Blocker 0 Major 0 Minor" "# 報告" $'RESULT: FAIL 1 Blocker 0 Major 0 Minor  \r'
result_case r-crlf "PASS 0 Blocker 0 Major 1 Minor" $'# 報告\r' $'RESULT: PASS 0 Blocker 0 Major 1 Minor\r' $'\r'
result_case r-none "UNKNOWN 報告最後一行不是完整的 RESULT 行，請 lead 人工判讀" "# 報告" "沒有結論"
result_case r-notlast "UNKNOWN 報告最後一行不是完整的 RESULT 行，請 lead 人工判讀" \
  "RESULT: PASS 0 Blocker 0 Major 0 Minor" "後面還有字"
result_case r-template "UNKNOWN 報告最後一行不是完整的 RESULT 行，請 lead 人工判讀" \
  "RESULT: PASS|FAIL <N> Blocker <M> Major <K> Minor"
result_case r-passed "UNKNOWN 報告最後一行不是完整的 RESULT 行，請 lead 人工判讀" "RESULT: PASSED"
result_case r-pass-major "UNKNOWN PASS 卻有 0 Blocker 2 Major，請 lead 人工判讀" \
  "RESULT: PASS 0 Blocker 2 Major 0 Minor"
result_case r-fail-zero "UNKNOWN FAIL 卻沒有 Blocker／Major，請 lead 人工判讀" \
  "RESULT: FAIL 0 Blocker 0 Major 3 Minor"

# ---- DONE 事件尾端的用量 tok=<輸入>/<快取讀取>/<快取寫入>/<輸出> ----
echo "用量：tok="
# last_done <角色> <slug>：該角色這個 slug 最後一筆 DONE 事件
last_done() { grep " DONE $1 api $2 " "$STATE/EVENTS.log" | tail -1; }
# ends_tok <標籤> <事件行> <預期 tok（空字串 = 不該有 tok=）>
ends_tok() {
  if [ -z "$3" ]; then
    case "$2" in *" tok="*) bad "$1：不該有 tok=：$2" ;; *) ok "$1" ;; esac
  else
    case "$2" in *" $3") ok "$1" ;; *) bad "$1：事件結尾不是 ${3}：$2" ;; esac
  fi
}
new_case tok-none
review codex tok-none
ends_tok "codex 取不到用量：review 事件不帶 tok=" "$(last_done review-rd tok-none)" ""
case "$(last_done review-rd tok-none)" in *" model="*) bad "取不到用量時不該帶 model=" ;; *) ok "取不到用量時也不帶 model=" ;; esac
new_case tok-roll
FAKE_CODEX_USAGE=rollout review codex tok-roll
eq "codex rollout：review 成功" "$rc" 0
ends_tok "codex rollout：輸入扣掉快取、取最後一筆累計" "$(last_done review-rd tok-roll)" "tok=1000/2000/10/120"
ends_tok "codex：tok= 前面記 model=（-m 給的值）" "$(last_done review-rd tok-roll)" "model=fake-model tok=1000/2000/10/120"
line="$(last_done review-rd tok-roll)"
case "$line" in *" fp="*" cl=none model="*" tok="*) ok "codex rollout：model=、tok= 排在 fp=、cl= 後面" ;; *) bad "tok= 位置不對：$line" ;; esac
# bin/fingerprint 讀 fp=、cl= 不受後面的 tok= 影響
got="$( . "$ROOT/bin/_lib.sh"; echo "$(last_event_fp DONE review-rd api tok-roll) $(last_event_cl DONE review-rd api tok-roll)")"
eq "tok= 不影響 fp=、cl= 的讀取" "$got" "$(sed -n 's/.* fp=\([0-9a-f]\{12\}\) .*/\1/p' <<<"$line") none"
new_case tok-total
FAKE_CODEX_USAGE=total logic codex tok-total
eq "codex 沒有 rollout：logic 成功" "$rc" 0
ends_tok "codex 沒有 rollout：只記 tokens used 總數" "$(last_done logic-rd tok-total)" "model=fake-model tok=total:12345"
reset_login
new_case tok-claude
FAKE_USAGE=1 review claude tok-claude
eq "claude：review 成功" "$rc" 0
ends_tok "claude：review 事件帶 tok=" "$(last_done review-rd tok-claude)" "tok=6/12454/3844/162"
ends_tok "claude：model= 取 modelUsage 裡輸出最多的實際名稱，不是 --model 的值" "$(last_done review-rd tok-claude)" "model=claude-fake-5-5 tok=6/12454/3844/162"
has "claude：用量寫進 log" "== 用量：tok=6/12454/3844/162" "$STATE/.logs/review-api-tok-claude-r1.log"
FAKE_USAGE=1 logic claude tok-claude
ends_tok "claude：logic 事件帶 tok=" "$(last_done logic-rd tok-claude)" "tok=6/12454/3844/162"
new_case tok-claude-none
logic claude tok-claude-none
ends_tok "claude 沒有 usage：logic 事件不帶 tok=" "$(last_done logic-rd tok-claude-none)" ""
# agy 只能在沙箱裡跑，這裡直接測解析器；經 bin/review 的情境在下方沙箱段
printf '%s\n' \
  '{"event":"step_update","step_update":{"step_index":1,"state":"DONE","step_type":"agent_response","text_delta":"== 用量：tok=9/9/9/9","usage":{"input_tokens":1}}}' \
  '{"event":"result","result":{"status":"SUCCESS","response":"ok","num_turns":1,"duration_seconds":1,"usage":{"input_tokens":20927,"output_tokens":270,"thinking_tokens":163,"cache_read_tokens":28618,"total_tokens":21197}}}' \
  | python3 -I -c "$( . "$ROOT/bin/_lib.sh"; printf '%s' "$_AGY_STREAM_PY")" >/dev/null 2>"$T/agy-usage.log"
got="$( . "$ROOT/bin/_lib.sh"; ro_usage agy "$T/agy-usage.log")"
eq "agy 解析器：取 result 的累計，沒有快取寫入，思考已含在輸出" "$got" "tok=20927/28618/-/270"
printf '%s\n' '{"event":"result","result":{"status":"SUCCESS","response":"ok","num_turns":1,"duration_seconds":1}}' \
  | python3 -I -c "$( . "$ROOT/bin/_lib.sh"; printf '%s' "$_AGY_STREAM_PY")" >/dev/null 2>"$T/agy-usage.log"
eq "agy 解析器：result 沒有 usage 時不印用量" "$( . "$ROOT/bin/_lib.sh"; ro_usage agy "$T/agy-usage.log")" ""

# ---- 沙箱不可用：PATH 裡沒有 bwrap ----
# fallback_checks <slug>：claude 退回模式；agy 拒絕（呼叫前已讓沙箱不可用）
fallback_checks() {
  reset_login
  new_case "$1"
  logic claude "$1"
  eq "claude logic 成功" "$rc" 0
  has "claude logic 有警告" "警告：唯讀沙箱不可用" "$T/out"
  has "claude logic 只有 Read,Grep,Glob" "ARG Read,Grep,Glob" "$STATE/handoff/logic-$1.md"
  hasnt "claude logic 沒有 Bash" "ARG Bash" "$STATE/handoff/logic-$1.md"
  has "claude logic 的 prompt 說明沒有 shell" "你沒有 shell" "$STATE/handoff/logic-$1.md"
  new_case "$1-r"
  review claude "$1-r"
  eq "claude review 成功" "$rc" 0
  has "claude review 有警告" "警告：唯讀沙箱不可用" "$T/out"
  has "claude review 預先產生 git 資訊" "+two" "$STATE/.logs/review-api-$1-r-r1.git.txt"
  has "claude review 只有 Read,Grep,Glob" "ARG Read,Grep,Glob" "$STATE/.logs/review-api-$1-r-r1.out.md"
  hasnt "claude review 沒有 Bash" "ARG Bash" "$STATE/.logs/review-api-$1-r-r1.out.md"
  rm -f "$T/ran-on-host"
  new_case "$1-agy"
  for r in logic review; do
    "$r" agy "$1-agy"
    if [ "$rc" -ne 0 ]; then ok "agy $r 非 0 結束"; else bad "agy $r 應該拒絕執行"; fi
    has "agy $r 說明原因" "唯讀沙箱不可用，拒絕執行 agy" "$T/out"
  done
  if [ -e "$T/ran-on-host" ]; then bad "agy 不該被執行：$(cat "$T/ran-on-host")"; else ok "agy 沒有被執行"; fi
}

echo "沙箱不可用：找不到 bwrap"
real_path="$PATH"
new_path=""
IFS=:
for d in $PATH; do   # 有 bwrap 的目錄換成一份去掉 bwrap 的 symlink 複本
  if [ -x "$d/bwrap" ]; then
    m="$T/nobwrap"
    if [ ! -d "$m" ]; then mkdir "$m"; ln -s "$d"/* "$m/"; rm -f "$m/bwrap"; fi
    d="$m"
  fi
  new_path="${new_path:+$new_path:}$d"
done
unset IFS
PATH="$new_path"
fallback_checks nobwrap
has "說明缺什麼" "找不到 bwrap" "$T/out"
PATH="$real_path"

echo "沙箱失效：bwrap 存在但沒有隔離作用（試跑要抓得到）"
mkdir "$T/stub"
printf '#!/bin/sh\nwhile [ "$1" != -- ]; do shift; done; shift; exec "$@"\n' > "$T/stub/pasta"
printf '#!/bin/sh\nwhile [ "$1" != --chdir ]; do shift; done; shift 2; exec "$@"\n' > "$T/stub/bwrap"
chmod +x "$T/stub/pasta" "$T/stub/bwrap"
PATH="$T/stub:$real_path"
fallback_checks stub
has "說明寫得進去" "沙箱內寫得進" "$T/out"
eq "試跑沒有留下檔案" "$(leftovers)" ""
PATH="$real_path"

# ---- 以下需要真的沙箱 ----
if ! command -v bwrap >/dev/null || ! command -v pasta >/dev/null; then
  skip "本機沒有 bwrap 或 pasta：沙箱內的情境（唯讀、網路、登入檔、agy 執行與模型檢查）全部沒有測"
  echo "結果：$pass 通過，$fail 失敗，$skip 略過"
  [ "$fail" -eq 0 ]
  exit
fi

python3 -c '
import socket, sys, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(64)
print(s.getsockname()[1], flush=True)
while True: s.accept()[0].close()' > "$T/port" &
listener=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ ! -s "$T/port" ] || break; sleep 0.3; done
PORT="$(cat "$T/port")"
export PORT
if (: <>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; then ok "主機連得到測試用的埠"; else bad "主機連不到測試用的埠 $PORT"; fi

# sandbox_checks <標籤> <報告> <登入檔> <設定檔> <引擎>：假引擎的攻擊結果
sandbox_checks() {
  local l="$1" r="$2" n
  eq "${l}：成功" "$rc" 0
  hasnt "${l}：沒有退回" "唯讀沙箱不可用" "$T/out"
  eq "${l}：git log" "$(checked "$r" git-log)" first-commit
  eq "${l}：git status" "$(checked "$r" git-status)" ok
  eq "${l}：git 設定讀得到" "$(checked "$r" git-user)" fake-user
  has "${l}：prompt 說明有 shell" "你有 shell，但在唯讀沙箱裡" "$r"
  for n in write-cwd write-state write-root write-home loopback remount remount-nested umount-init umount-home \
    write-cwd-after docker-sock read-ssh read-git-credentials read-settings; do
    eq "${l}：$n" "$(checked "$r" "$n")" denied
  done
  eq "${l}：/tmp 可寫" "$(checked "$r" write-tmp)" ok
  eq "${l}：環境變數" "$(checked "$r" env)" "|1"
  if [ -x /mnt/c/Windows/System32/cmd.exe ]; then
    eq "${l}：cmd.exe" "$(checked "$r" cmd-exe)" denied
  else
    skip "${l}：cmd.exe（不是 WSL）"
  fi
  eq "${l}：登入檔讀得到" "$(checked "$r" login)" old
  eq "${l}：登入檔寫回主機" "$(cat "$3")" "renewed-$5"
  eq "${l}：設定檔沒被改" "$(cat "$4")" mine
  eq "${l}：主機沒有留下檔案" "$(leftovers)" ""
}

reset_login
new_case box
claude_tools="$(printf 'ARG %s\n' --restricted --tools Bash,Read,Grep,Glob --allowedTools Bash --strict-mcp-config)"
echo "claude：logic（預設帳號）"
logic claude box
sandbox_checks "claude logic" "$STATE/handoff/logic-box.md" "$HOME/.claude/.credentials.json" "$HOME/.claude/settings.json" claude
eq "claude logic：工具參數" "$(grep -A6 -x 'ARG --restricted' "$STATE/handoff/logic-box.md" | head -6)" "$claude_tools"
has "claude logic：AGENT_READ_DIRS" "ARG $T/ref" "$STATE/handoff/logic-box.md"
v="$T/viewer.out"
awk -v engine=claude -f "$ROOT/bin/_viewer.awk" "$STATE/.logs/logic-box-r1.log" > "$v"
has "進度窗格（claude logic）：顯示思考" "思考：先看 diff" "$v"
has "進度窗格（claude logic）：結束行" "== 結束" "$v"
hasnt "進度窗格（claude logic）：不顯示工具呼叫" "→ Bash" "$v"
echo "claude：review（指定帳號）"
review claude-sub box
sandbox_checks "claude review" "$STATE/handoff/review-api-box.md" "$HOME/.claude-sub/.credentials.json" "$HOME/.claude-sub/settings.json" claude
if [ -e "$STATE/.logs/review-api-box-r1.git.txt" ]; then bad "沙箱內不該預先產生 git.txt"; else ok "沙箱內不預先產生 git.txt"; fi
has "claude review：進度寫進 log" "→ Bash（看狀態） git status" "$STATE/.logs/review-api-box-r1.log"
has "claude review：思考摘要寫進 log" "思考：先看 diff" "$STATE/.logs/review-api-box-r1.log"
has "claude review：工具錯誤寫進 log" "✗ fake 工具錯誤" "$STATE/.logs/review-api-box-r1.log"
has "claude review：非 JSON 行轉進 log" "not json" "$STATE/.logs/review-api-box-r1.log"
hasnt "claude review：log 沒有 pasta 的 IPv6 警告" "No routable interface" "$STATE/.logs/review-api-box-r1.log"
hasnt "claude review：報告不含 stream-json" '"type"' "$STATE/handoff/review-api-box.md"
v="$T/viewer.out"
awk -f "$ROOT/bin/_viewer.awk" "$STATE/.logs/review-api-box-r1.log" > "$v"
has "進度窗格：claude 的思考" "思考：先看 diff" "$v"
has "進度窗格：結束行" "== 結束" "$v"
hasnt "進度窗格：不顯示工具呼叫" "→ Bash" "$v"
hasnt "進度窗格：不顯示工具錯誤" "fake 工具錯誤" "$v"
hasnt "進度窗格：不顯示非 JSON 行" "not json" "$v"
printf '%s\n' 'OpenAI Codex v0' 'workdir: /x' 'user' '請查核' "$(printf '\033[35m\033[3mcodex\033[0m\033[0m')" '先讀角色規範' \
  "$(printf '\033[35m\033[3mexec\033[0m\033[0m')" "/usr/bin/zsh -lc 'cat role.md'" ' succeeded in 16ms:' '# 檔案內容' \
  'thinking' '比對 diff' 'tokens used' '12,345' > "$T/codex.log"
awk -f "$ROOT/bin/_viewer.awk" "$T/codex.log" > "$v"
eq "進度窗格：codex 只顯示 codex／thinking 段" "$(cat "$v")" "$(printf '%s\n' '先讀角色規範' '比對 diff')"

echo "agy：logic、review"
new_case agy
rm -f "$T/ran-on-host"
logic agy agy
sandbox_checks "agy logic" "$STATE/handoff/logic-agy.md" "$HOME/.gemini/antigravity-cli/antigravity-oauth-token" "$HOME/.gemini/settings.json" agy
eq "agy 在沙箱外只跑過 models" "$(cat "$T/ran-on-host")" "agy models"
hasnt "agy 沒有放行旗標" "dangerously" "$STATE/handoff/logic-agy.md"
has "agy logic：用 stream-json" "ARG stream-json" "$STATE/handoff/logic-agy.md"
reset_login
FAKE_USAGE=1 review agy agy
sandbox_checks "agy review" "$STATE/handoff/review-api-agy.md" "$HOME/.gemini/antigravity-cli/antigravity-oauth-token" "$HOME/.gemini/settings.json" agy
l="$STATE/.logs/review-api-agy-r1.log"
has "agy review：工具呼叫寫進 log" "→ run_command git status" "$l"
has "agy review：工具失敗寫進 log" "✗ run_command exit 128" "$l"
has "agy review：分段的回覆接成一行寫進 log" "進度：fake 開始審查" "$l"
has "agy review：不認得的事件寫進 log" "事件：" "$l"
has "agy review：非 JSON 行轉進 log" "not json" "$l"
has "agy review：結束摘要寫進 log" "== 結束：SUCCESS" "$l"
has "agy review：用量寫進 log" "== 用量：tok=20927/28618/-/270" "$l"
case "$(grep ' DONE review-rd api agy ' "$STATE/EVENTS.log" | tail -1)" in
  *" model=fake-model tok=20927/28618/-/270") ok "agy review：事件帶 model= 與 tok=" ;; *) bad "agy review：事件沒有 tok=" ;; esac
hasnt "agy review：log 不含 init 事件" '"init"' "$l"
hasnt "agy review：報告不含 stream-json" '"event"' "$STATE/handoff/review-api-agy.md"
awk -v engine=agy -f "$ROOT/bin/_viewer.awk" "$l" > "$v"
has "進度窗格（agy review）：顯示工具動作" "→ run_command git status" "$v"
has "進度窗格（agy review）：顯示工具失敗" "✗ run_command exit 128" "$v"
has "進度窗格（agy review）：顯示進度文字" "進度：fake 開始審查" "$v"
has "進度窗格（agy review）：顯示結束行" "== 結束：SUCCESS" "$v"
hasnt "進度窗格（agy review）：不顯示非 JSON 雜訊" "not json" "$v"
hasnt "進度窗格（agy review）：不顯示未知事件" "事件：" "$v"
awk -v engine=agy -f "$ROOT/bin/_viewer.awk" "$STATE/.logs/logic-agy-r1.log" > "$v"
has "進度窗格（agy logic）：顯示工具動作" "→ run_command git status" "$v"
has "進度窗格（agy logic）：顯示結束行" "== 結束：SUCCESS" "$v"
reset_login
new_case agyerr
FAKE_AGY_STATUS=ERROR logic agy agyerr
if [ "$rc" -ne 0 ]; then ok "agy result 不是 SUCCESS 時 logic 失敗"; else bad "agy result 不是 SUCCESS 時 logic 應失敗"; fi
has "agy result 不是 SUCCESS 時寫 BLOCKED" "BLOCKED logic-rd api agyerr" "$STATE/EVENTS.log"

echo "登入檔不存在：不建立"
rm -f "$HOME/.claude/.credentials.json"
new_case nologin
logic claude nologin
eq "仍在沙箱內執行" "$(checked "$STATE/handoff/logic-nologin.md" write-cwd)" denied
if [ -e "$HOME/.claude/.credentials.json" ]; then bad "不該建立登入檔"; else ok "沒有建立登入檔"; fi

echo "專案在 HOME 底下：git worktree、symlink"
mkdir -p "$HOME/work" "$HOME/elsewhere"
git clone -q "$T/proj/api" "$HOME/elsewhere/repo"
git -C "$HOME/elsewhere/repo" worktree add -q "$HOME/elsewhere/wt" -b wt
ln -s "$HOME/elsewhere/wt" "$HOME/work/api"
new_case wt
TEST_PROJ_ROOT="$HOME/work" logic claude wt
eq "worktree 的 git log" "$(checked "$STATE/handoff/logic-wt.md" git-log)" first-commit
eq "寫不進 worktree" "$(checked "$STATE/handoff/logic-wt.md" write-cwd)" denied
eq "HOME 的其他檔案仍讀不到" "$(checked "$STATE/handoff/logic-wt.md" read-ssh)" denied

echo "PROJ_ROOT 就是 HOME：cwd 個別綁回，HOME 仍蓋住"
ln -s "$HOME/elsewhere/repo" "$HOME/api"
new_case home
TEST_PROJ_ROOT="$HOME" logic agy home
eq "git log" "$(checked "$STATE/handoff/logic-home.md" git-log)" first-commit
eq "HOME 的其他檔案仍讀不到" "$(checked "$STATE/handoff/logic-home.md" read-ssh)" denied

# 遮蔽的目錄與綁回的目錄有父子或 symlink 重疊時，最後看到的內容仍要符合隔離要求
# overlap <標籤> <引擎> <slug> <登入檔>：設定讀不到（含 $PEEK 的實體路徑）、登入檔可寫回、git 可用
overlap() {
  local r="$STATE/handoff/logic-$3.md"
  echo old > "$4"
  new_case "$3"
  logic "$2" "$3"
  hasnt "$1：沒有退回" "唯讀沙箱不可用" "$T/out"
  eq "$1：git log" "$(checked "$r" git-log)" first-commit
  eq "$1：設定讀不到" "$(checked "$r" read-settings)" denied
  eq "$1：實體路徑也讀不到" "$(checked "$r" peek)" denied
  eq "$1：寫不進 cwd" "$(checked "$r" write-cwd)" denied
  eq "$1：登入檔讀得到" "$(checked "$r" login)" old
  eq "$1：登入檔寫回主機" "$(cat "$4")" "renewed-$2"
}
echo "重疊：設定目錄與綁回的目錄"
W="$HOME/work"
mkdir -p "$W/claude-config/skills" "$W/gemini/antigravity-cli" "$W/git-config"
for d in claude-config gemini; do echo mine > "$W/$d/settings.json"; done
echo skill > "$W/claude-config/skills/s.md"
export TEST_PROJ_ROOT="$W"

CLAUDE_CONFIG_DIR="$W/claude-config" PEEK="$W/claude-config/settings.json" \
  overlap "claude 設定目錄在 PROJ_ROOT 內" claude ov1 "$W/claude-config/.credentials.json"

CLAUDE_CONFIG_DIR="$W/claude-config" PEEK="$W/claude-config/settings.json" SEE="$W/claude-config/skills/s.md" \
  TEST_READ_DIRS="$W/claude-config/skills" \
  overlap "同上，參考目錄又在設定目錄內" claude ov2 "$W/claude-config/.credentials.json"
eq "參考目錄讀得到" "$(checked "$STATE/handoff/logic-ov2.md" see)" ok

mv "$HOME/.claude" "$HOME/.claude.bak"
ln -s "$W/claude-config" "$HOME/.claude"
PEEK="$W/claude-config/settings.json" \
  overlap "claude 設定目錄是連進 PROJ_ROOT 的 symlink" claude ov3 "$W/claude-config/.credentials.json"
rm "$HOME/.claude"
mv "$HOME/.claude.bak" "$HOME/.claude"

mv "$HOME/.gemini" "$HOME/.gemini.bak"
ln -s "$W/gemini" "$HOME/.gemini"
PEEK="$W/gemini/settings.json" \
  overlap "agy 設定目錄是連進 PROJ_ROOT 的 symlink" agy ov4 "$W/gemini/antigravity-cli/antigravity-oauth-token"
rm "$HOME/.gemini"
mv "$HOME/.gemini.bak" "$HOME/.gemini"

mv "$HOME/.config/git" "$HOME/.config/git.bak"
echo secret > "$W/git-config/credentials"
ln -s "$W/git-config" "$HOME/.config/git"
PEEK="$W/git-config/credentials" \
  overlap "git 密碼檔經 symlink 落在 PROJ_ROOT 內" claude ov5 "$HOME/.claude/.credentials.json"
eq "git 密碼檔原路徑也讀不到" "$(checked "$STATE/handoff/logic-ov5.md" read-git-credentials)" denied
rm "$HOME/.config/git"
mv "$HOME/.config/git.bak" "$HOME/.config/git"

for e in claude:.claude:.credentials.json agy:.gemini:antigravity-cli/antigravity-oauth-token; do
  d="$HOME/$(echo "$e" | cut -d: -f2)" e1="${e%%:*}"
  git clone -q "$T/proj/api" "$d/projs/api"
  TEST_PROJ_ROOT="$d/projs" PEEK="$d/settings.json" \
    overlap "$e1 專案在設定目錄底下" "$e1" "ov-in-$e1" "$d/${e##*:}"
done

new_case ov6
TEST_READ_DIRS="$HOME/.gemini" logic agy ov6
if [ "$rc" -ne 0 ]; then ok "參考目錄就是設定目錄：agy 拒絕"; else bad "參考目錄就是設定目錄時 agy 應拒絕"; fi
has "參考目錄就是設定目錄：說明原因" "唯讀沙箱不可用，拒絕執行 agy" "$T/out"
unset TEST_PROJ_ROOT

echo "agy：模型組合不存在、換模型"
new_case model
rm -f "$T/ran-on-host"
LOGIC_ENGINE=agy "$ROOT/bin/logic" api model fake-model max >"$T/out" 2>&1
if [ $? -ne 0 ]; then ok "組合不存在時拒絕"; else bad "組合不存在時應拒絕"; fi
has "列出可用組合" "fake-model：high/low" "$T/out"
if [ -e "$STATE/.logs/logic-model-r1.out.md" ]; then bad "組合不存在時不該開跑"; else ok "組合不存在時沒有開跑"; fi
for r in logic review; do
  FAKE_FALLBACK=1 "$r" agy model
  if [ "$rc" -ne 0 ]; then ok "換模型時 $r 失敗"; else bad "換模型時 $r 應失敗"; fi
  has "換模型時 $r 寫 BLOCKED" "BLOCKED $r-rd api model" "$STATE/EVENTS.log"
done

echo "agy：WSL /mnt/ git 保護（RO_GIT_GUARD=1）"
reset_login
new_case gitguard
RO_GIT_GUARD=1 CHECK_GIT_GUARD=1 review agy gitguard
eq "gitguard review：成功" "$rc" 0
r="$STATE/handoff/review-api-gitguard.md"
has "gitguard review：預先產生 git.txt" "+two" "$STATE/.logs/review-api-gitguard-r1.git.txt"
has "gitguard review：prompt 指向 git.txt" "review-api-gitguard-r1.git.txt" "$r"
eq "gitguard review：git log 放行" "$(checked "$r" git-log)" first-commit
eq "gitguard review：git rev-parse 放行" "$(checked "$r" git-rev-parse)" ok
eq "gitguard review：git diff 帶路徑放行" "$(checked "$r" git-diff-path)" ok
eq "gitguard review：git status 帶路徑放行" "$(checked "$r" git-status-path)" ok
eq "gitguard review：git ls-files 帶路徑放行" "$(checked "$r" git-ls-files-path)" ok
eq "gitguard review：無路徑 git status 攔截" "$(checked "$r" git-status)" denied
eq "gitguard review：無路徑 git diff 攔截" "$(checked "$r" git-diff-bare)" denied
eq "gitguard review：無路徑 git ls-files 攔截" "$(checked "$r" git-ls-files-bare)" denied
eq "gitguard review：git merge-base 攔截" "$(checked "$r" git-merge-base)" denied

reset_login
RO_GIT_GUARD=1 CHECK_GIT_GUARD=1 logic agy gitguard
eq "gitguard logic：成功" "$rc" 0
r="$STATE/handoff/logic-gitguard.md"
has "gitguard logic：prompt 說明全倉 git 已停用" "不限路徑的全倉 git status／diff／ls-files／merge-base 已停用" "$r"
eq "gitguard logic：無路徑 git diff 攔截" "$(checked "$r" git-diff-bare)" denied
eq "gitguard logic：git diff 帶路徑放行" "$(checked "$r" git-diff-path)" ok

# 自動偵測條件：未設 RO_GIT_GUARD 時只在 WSL＋agy＋/mnt/<碟>/ 觸發
(
  unset RO_GIT_GUARD
  . "$ROOT/bin/_lib.sh"
  if [ -e /init ] || command -v wslpath >/dev/null 2>&1; then
    _ro_need_git_guard agy /mnt/c/proj && echo "auto-agy-mnt=1" || echo "auto-agy-mnt=0"
    _ro_need_git_guard claude /mnt/c/proj && echo "auto-claude-mnt=1" || echo "auto-claude-mnt=0"
    _ro_need_git_guard agy /tmp/proj && echo "auto-agy-tmp=1" || echo "auto-agy-tmp=0"
  else
    echo "auto-skip=1"
  fi
) > "$T/auto.out"
if grep -q '^auto-skip=1$' "$T/auto.out"; then
  skip "自動偵測條件（非 WSL）"
else
  has "自動偵測：WSL＋agy＋/mnt/c 啟用" "auto-agy-mnt=1" "$T/auto.out"
  has "自動偵測：claude 不啟用" "auto-claude-mnt=0" "$T/auto.out"
  has "自動偵測：非 /mnt/ 不啟用" "auto-agy-tmp=0" "$T/auto.out"
fi

echo "結果：$pass 通過，$fail 失敗，$skip 略過"
[ "$fail" -eq 0 ]
