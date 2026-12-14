#!/usr/bin/env bash
# tests/live-ro-viewer.sh — 真實引擎端到端測試：驗證所有 review／logic 引擎皆可正常完成且進度窗格可看到思考／進度
#
#   bash tests/live-ro-viewer.sh [--mnt] [--engines codex,claude-sub,agy]
#
# 說明：
# - 使用獨立暫存目錄、暫存 TEAM_STATE 與暫存 TMUX_SOCKET，不碰正式團隊資料與正式 tmux。
# - 會實際呼叫各引擎 API（消耗少量額度），請手動執行，不併入離線測試。
# - 預設在 /tmp 建微型 git repo；加 --mnt 時建在框架 repo 旁暫存目錄（/mnt/<碟>/，結束自動刪除），
#   可一併驗證 WSL /mnt/ 下 agy 的 RO_GIT_GUARD（攔截背景 git＋預產 .git.txt）。
# - 模型與 effort 可透過環境變數覆寫：
#     CODEX_MODEL (預設 gpt-6-luna) / CODEX_EFFORT (預設 low)
#     CLAUDE_MODEL (預設 sonnet)    / CLAUDE_EFFORT (預設 high)
#     AGY_MODEL (預設 gemini-4-neon) / AGY_EFFORT (預設 low)

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
USE_MNT=0
ENGINES_CSV="${LIVE_ENGINES:-codex,claude-sub,agy}"

while [ $# -gt 0 ]; do
  case "$1" in
    --mnt) USE_MNT=1; shift ;;
    --engines) ENGINES_CSV="$2"; shift 2 ;;
    -h|--help)
      sed -n '2,15p' "$0"
      exit 0 ;;
    *) echo "不認得的參數：$1" >&2; exit 2 ;;
  esac
done

CODEX_MODEL="${CODEX_MODEL:-gpt-6-luna}"
CODEX_EFFORT="${CODEX_EFFORT:-low}"
CLAUDE_MODEL="${CLAUDE_MODEL:-sonnet}"
CLAUDE_EFFORT="${CLAUDE_EFFORT:-high}"
AGY_MODEL="${AGY_MODEL:-gemini-4-neon}"
AGY_EFFORT="${AGY_EFFORT:-low}"

export PATH="$HOME/.local/bin:$PATH"
CODEX_BIN="${CODEX_BIN:-$(command -v codex 2>/dev/null || echo "$HOME/.local/bin/codex")}"
CLAUDE_BIN="${CLAUDE_BIN:-$(command -v claude 2>/dev/null || echo "$HOME/.local/bin/claude")}"
AGY_BIN="${AGY_BIN:-$(command -v agy 2>/dev/null || echo "$HOME/.local/bin/agy")}"

T="$(cd -P "$(mktemp -d "${TMPDIR:-/tmp}/live-ro-viewer.XXXXXX")" && pwd)"
MNT_TMP=""
if [ "$USE_MNT" = 1 ]; then
  MNT_TMP="$(mktemp -d "$ROOT/.tmp-live-ro-viewer.XXXXXX")"
  PROJ_BASE="$MNT_TMP"
else
  PROJ_BASE="$T/proj"
  mkdir -p "$PROJ_BASE"
fi

SOCK="live-ro-$$"
cleanup() {
  tmux -L "$SOCK" kill-session -t =live-ro 2>/dev/null || true
  rm -rf "${T:?}"
  [ -z "$MNT_TMP" ] || rm -rf "${MNT_TMP:?}"
}
trap cleanup EXIT

pass=0 fail=0
ok()  { pass=$((pass + 1)); echo "  ok    $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL  $1"; }

unset TEAM_WS TEAM_ROOT TEAM_STATE PROJ_ROOT LOGS EVENTS TMUX_SESSION TMUX_SESSION_BASE _AITS_WS_DERIVED
unset CLAUDE_CONFIG_DIR REVIEW_ENGINE LOGIC_ENGINE AGENT_READ_DIRS CLAUDE_ACCOUNT CLAUDE_ACCOUNT_FILE RO_GIT_GUARD

STATE="$T/state"
mkdir -p "$STATE/tasks" "$STATE/handoff" "$STATE/roles" "$T/tmux"
export TEAM_ENV="$T/team.env" VIEWER_LINGER=0 TMUX_TMPDIR="$T/tmux"

cat > "$TEAM_ENV" <<EOF
TEAM_STATE="$STATE"
PROJ_ROOT="$PROJ_BASE"
TMUX_SESSION="live-ro"
TMUX_SOCKET="$SOCK"
CODEX_BIN="$CODEX_BIN"
CLAUDE_BIN="$CLAUDE_BIN"
AGY_BIN="$AGY_BIN"
AGENT_READ_DIRS=""
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=core.autocrlf GIT_CONFIG_VALUE_0=true GIT_CONFIG_KEY_1=core.safecrlf GIT_CONFIG_VALUE_1=false
export PATH="$HOME/.local/bin:\$PATH"
EOF

# 建立微型 git repo（base commit + 一筆簡單改動）
DEMO="$PROJ_BASE/demo"
mkdir -p "$DEMO"
git -C "$DEMO" init -q
git -C "$DEMO" config user.name "live-test"
git -C "$DEMO" config user.email "live-test@example.invalid"
cat > "$DEMO/calc.py" <<'EOF'
def add(a, b):
    return a + b
EOF
git -C "$DEMO" add calc.py
git -C "$DEMO" commit -q -m "init calc"
BASE="$(git -C "$DEMO" rev-parse HEAD)"

cat > "$DEMO/calc.py" <<'EOF'
def add(a, b):
    return a + b


def calc_discount(amount, tier):
    """依會員等級與消費金額計算折扣後整數金額。"""
    if amount < 0:
        raise ValueError("amount must be >= 0")
    rates = {"gold": 0.85, "silver": 0.9, "normal": 1.0}
    rate = rates.get(tier, 1.0)
    return int(round(amount * rate))
EOF

cat > "$STATE/roles/demo-rd.md" <<'EOF'
# demo-rd 專案規範
- 金額輸入為負數時必須丟出 ValueError，不可靜默回傳負值或 0。
- 未知會員等級須退回原價（1.0），不可丟 KeyError。
EOF

make_case() {
  local slug="$1"
  cat > "$STATE/tasks/demo-$slug.md" <<EOF
# 任務書：demo-$slug

| 欄位 | 內容 |
|---|---|
| 專案 cwd | \`$DEMO\` |

## 派工基準
- base commit：\`$BASE\`
- 派工前無其他改動

## 驗收清單
1. \`calc.py\` 新增 \`calc_discount(amount, tier)\`，gold 打 85 折、silver 打 9 折、其餘原價，結果四捨五入取整數。
2. \`amount < 0\` 時丟出 \`ValueError\`，\`amount == 0\` 時回傳 \`0\`。
3. 未知 \`tier\` 不得拋出例外，退回原價；保留既有 \`add(a, b)\` 行為不變。
EOF

  cat > "$STATE/handoff/demo-rd-$slug.md" <<'EOF'
# handoff：demo-rd

## 修改檔案
- `calc.py`：保留 `add(a, b)`，新增 `calc_discount(amount, tier)`，處理負數檢查、三種等級與未知等級預設值、四捨五入取整。

## 邊界與風險自查
- 確認 `amount == 0` 與未知 `tier` 皆不拋錯；浮點數四捨五入採用 Python 內建 `round`（銀行家捨入法），請審查是否符合需求。
EOF

  cat > "$STATE/tasks/logic-$slug.md" <<'EOF'
# logic 問題書

## 第 1 問
請檢查 `calc.py` 的 `calc_discount(amount, tier)` 在邊界條件（負數、0、未知 tier、金額如 105 的銀行家捨入法 vs 傳統四捨五入）有無潛在問題；請先思考再簡要回答。
EOF

  "$ROOT/bin/event" DONE demo-rd demo "$slug" "handoff/demo-rd-$slug.md" "live test case" >/dev/null
}

engine_base() {
  case "$1" in
    claude|claude-*) echo claude ;;
    *) echo "$1" ;;
  esac
}

engine_model() {
  case "$(engine_base "$1")" in
    codex)  echo "$CODEX_MODEL" ;;
    claude) echo "$CLAUDE_MODEL" ;;
    agy)    echo "$AGY_MODEL" ;;
  esac
}

engine_effort() {
  case "$(engine_base "$1")" in
    codex)  echo "$CODEX_EFFORT" ;;
    claude) echo "$CLAUDE_EFFORT" ;;
    agy)    echo "$AGY_EFFORT" ;;
  esac
}

run_one() {
  local kind="$1" eng="$2" slug="$3" base_eng model effort t0 t1 dur rc log report viewer_out lines ev
  base_eng="$(engine_base "$eng")"
  model="$(engine_model "$eng")"
  effort="$(engine_effort "$eng")"
  slug="${slug}-${eng//[^a-zA-Z0-9]/-}"
  make_case "$slug"

  echo
  echo "=== [$eng] bin/$kind ($model / $effort, cwd=$DEMO) ==="
  t0="$(date +%s)"
  if [ "$kind" = review ]; then
    REVIEW_ENGINE="$eng" "$ROOT/bin/review" demo demo "$slug" "$model" "$effort" >"$T/run.out" 2>&1 </dev/null
    rc=$?
    log="$STATE/.logs/review-demo-$slug-r1.log"
    report="$STATE/handoff/review-demo-$slug.md"
  else
    LOGIC_ENGINE="$eng" "$ROOT/bin/logic" demo "$slug" "$model" "$effort" >"$T/run.out" 2>&1 </dev/null
    rc=$?
    log="$STATE/.logs/logic-$slug-r1.log"
    report="$STATE/handoff/logic-$slug.md"
  fi
  t1="$(date +%s)"
  dur=$((t1 - t0))

  if [ "$rc" -eq 0 ]; then
    ok "$eng ${kind}：執行成功（${dur}s）"
  else
    bad "$eng ${kind}：執行失敗 rc=${rc}（${dur}s）：$(tail -n 3 "$T/run.out" | tr '\n' ' ')"
    [ ! -f "$log" ] || { echo "  --- log 尾段 ---"; tail -n 10 "$log" | sed 's/^/    /'; }
    return
  fi

  if [ -s "$report" ]; then ok "$eng ${kind}：產出非空報告"; else bad "$eng ${kind}：報告不存在或為空"; fi

  ev="$(grep "DONE ${kind}-rd demo ${slug} " "$STATE/EVENTS.log" | tail -1 || true)"
  if [ -n "$ev" ]; then
    ok "$eng ${kind}：EVENTS.log 寫入 DONE"
    if [ "$kind" = review ] && printf '%s\n' "$ev" | grep -q "UNKNOWN"; then
      bad "$eng ${kind}：RESULT 解析為 UNKNOWN：$ev"
    fi
  else
    bad "$eng ${kind}：EVENTS.log 沒有 DONE 事件"
  fi

  if [ "$USE_MNT" = 1 ] && [ "$base_eng" = agy ] && [ "$kind" = review ]; then
    if [ -s "$STATE/.logs/review-demo-$slug-r1.git.txt" ]; then
      ok "$eng ${kind}：/mnt/ 自動啟用 git guard 並預產 .git.txt"
    else
      bad "$eng ${kind}：/mnt/ 未預產 .git.txt"
    fi
  fi

  viewer_out="$T/viewer-${kind}-${slug}.txt"
  awk -v engine="$base_eng" -f "$ROOT/bin/_viewer.awk" "$log" > "$viewer_out"
  lines="$(wc -l < "$viewer_out" | tr -d ' ')"

  case "$base_eng" in
    claude)
      if grep -q '^思考：' "$viewer_out"; then
        ok "$eng ${kind}：進度窗格看得到思考摘要（共 ${lines} 行）"
      else
        bad "$eng ${kind}：進度窗格沒有「思考：」行（共 ${lines} 行）"
      fi
      if grep -q '^== 結束' "$viewer_out"; then ok "$eng ${kind}：進度窗格有結束行"; else bad "$eng ${kind}：進度窗格缺結束行"; fi
      ;;
    codex)
      if [ "$lines" -gt 0 ]; then
        ok "$eng ${kind}：進度窗格看得到思考／說明段落（共 ${lines} 行）"
      else
        bad "$eng ${kind}：進度窗格是空的（0 行）"
      fi
      ;;
    agy)
      if grep -qE '^(→ |進度：)' "$viewer_out"; then
        ok "$eng ${kind}：進度窗格看得到工具動作／進度文字（共 ${lines} 行）"
      else
        bad "$eng ${kind}：進度窗格沒有工具動作或進度行（共 ${lines} 行）"
      fi
      if grep -q '^== 結束' "$viewer_out"; then ok "$eng ${kind}：進度窗格有結束行"; else bad "$eng ${kind}：進度窗格缺結束行"; fi
      ;;
  esac

  echo "  --- 進度窗格輸出節錄（前 6 行）---"
  head -n 6 "$viewer_out" | sed 's/^/    /'
}

IFS=,
for eng in $ENGINES_CSV; do
  [ -n "$eng" ] || continue
  unset IFS
  run_one review "$eng" live
  run_one logic "$eng" live
  IFS=,
done
unset IFS

echo
echo "=== 總結：通過 ${pass}、失敗 ${fail} ==="
[ "$fail" -eq 0 ]
