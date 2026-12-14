# bin/_lib.sh — 所有腳本共用。由各腳本 source，不直接執行。
# 相容 macOS 內建 bash 3.2：不用關聯陣列、mapfile、${var,,}。
# 變數後面緊接非 ASCII 字元（全形標點、中文）時一律寫成 ${var}：bash 3.2 在 UTF-8 環境會把那個字元當成變數名稱的一部分。改完跑 bin/lint。

set -euo pipefail

TEAM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${TEAM_ENV:-$TEAM_ROOT/team.env}"

die()  { echo "錯誤：$*" >&2; exit 1; }
warn() { echo "警告：$*" >&2; }

# TEAM_STATE 的路徑經過 symlink 時，codex 的 workspace-write 沙箱會無法啟動，agent 每個指令都要核准。
warn_state_symlink() {
  local real
  real="$(cd -P "$TEAM_STATE" 2>/dev/null && pwd)" || return 0
  [ "$real" = "$TEAM_STATE" ] && return 0
  warn "TEAM_STATE 的路徑經過 symlink：${TEAM_STATE} → ${real}。codex 沙箱會因此無法啟動，請把 team.env 的 TEAM_STATE 改成實體路徑 ${real}"
}

if [ ! -f "$ENV_FILE" ]; then
  if [ -z "${TEAM_ENV:-}" ] && ls "$HOME"/.config/ai-team/teams/*.env >/dev/null 2>&1; then
    die "沒有設 TEAM_ENV，也找不到 ${ENV_FILE}。這台機器的團隊 env 檔在 ~/.config/ai-team/teams/：$(cd "$HOME/.config/ai-team/teams" && ls *.env | tr '\n' ' ')請用 TEAM_ENV=<env 檔> 指定。"
  fi
  die "找不到 ${ENV_FILE}。請先 cp $TEAM_ROOT/team.env.example 到 ~/.config/ai-team/teams/<團隊>.env（或 $TEAM_ROOT/team.env）並填寫。"
fi
# 未設 TEAM_WS 時保留外層 TMUX_SESSION（供 team.env 未宣告或使用 ${TMUX_SESSION:-...} 時覆寫，與舊版相容）；
# 設了 TEAM_WS（或承接自上層工作線派生的 TMUX_SESSION）時，先清掉再讀 team.env，確保以 team.env 基底重算不疊加。
if [ -n "${TEAM_WS:-}" ]; then
  unset TMUX_SESSION
elif [ -n "${_AITS_WS_DERIVED:-}" ] && [ "${TMUX_SESSION:-}" = "$_AITS_WS_DERIVED" ]; then
  unset TMUX_SESSION
fi
unset TMUX_SESSION_BASE _AITS_WS_DERIVED
# shellcheck source=/dev/null
. "$ENV_FILE"

: "${TEAM_STATE:?team.env 未設定 TEAM_STATE}"
case "$TEAM_STATE" in "~"*) TEAM_STATE="$HOME${TEAM_STATE:1}" ;; esac
case "$TEAM_STATE" in /*) ;; *) die "TEAM_STATE 必須是絕對路徑：$TEAM_STATE" ;; esac

PROJ_ROOT="${PROJ_ROOT:-}"
TMUX_SESSION_BASE="${TMUX_SESSION:-team}"
TEAM_WS="${TEAM_WS:-}"
if [ -n "$TEAM_WS" ]; then
  case "$TEAM_WS" in
    -*|*[!a-z0-9-]*) die "TEAM_WS 必須以小寫英數開頭，且只能含小寫英數與 -：$TEAM_WS" ;;
  esac
  TMUX_SESSION="${TMUX_SESSION_BASE}-${TEAM_WS}"
  _AITS_WS_DERIVED="$TMUX_SESSION"
  LOGS="$TEAM_STATE/.logs/ws/$TEAM_WS"
else
  TMUX_SESSION="$TMUX_SESSION_BASE"
  LOGS="$TEAM_STATE/.logs"
fi
AGENTS_WIN="agents"
# pane 框線文字：agent 顯示「角色 · 引擎」，唯讀角色的進度窗格（@viewer）顯示其名稱
PANE_BORDER_FORMAT=' #{?@role,#{@role} · #{@engine},#{@viewer}} '
# agents window 的 pane 排列方式（tmux select-layout）：even-vertical（預設）／tiled／main-vertical…
TEAM_LAYOUT="${TEAM_LAYOUT:-even-vertical}"
DEFAULT_MODEL="${DEFAULT_MODEL:-}"
CODEX_APPROVAL="${CODEX_APPROVAL:-on-request}"
CODEX_LEAD_SANDBOX="${CODEX_LEAD_SANDBOX:-}"
# 預設值不能直接寫在 ${:-} 裡：bash 3.2 會把其中的 ' 當成引號
DEFAULT_APPROVAL_PATTERN="Would you like to|Yes, proceed|don't ask again|Allow command"
APPROVAL_PATTERN="${APPROVAL_PATTERN:-$DEFAULT_APPROVAL_PATTERN}"
WORKING_PATTERN="${WORKING_PATTERN:-Working|esc to interrupt}"
TMUX_SOCKET="${TMUX_SOCKET:-}"
CODEX_BIN="${CODEX_BIN:-codex}"
CLAUDE_BIN="${CLAUDE_BIN:-claude}"
AGY_BIN="${AGY_BIN:-agy}"
AGY_HOOKS_FILE="${AGY_HOOKS_FILE:-$HOME/.gemini/config/hooks.json}"
# claude 帳號（見 claude_config_dir）：CLAUDE_ACCOUNT_FILE 的內容優先，其次 CLAUDE_ACCOUNT；都空就用 claude 自己的預設設定目錄
CLAUDE_ACCOUNT="${CLAUDE_ACCOUNT:-}"
CLAUDE_ACCOUNT_FILE="${CLAUDE_ACCOUNT_FILE:-}"
# claude agent 額外可讀的目錄（規範庫、需求筆記…），冒號分隔；相對路徑以 PROJ_ROOT 為基準（見 agent_read_dirs）
AGENT_READ_DIRS="${AGENT_READ_DIRS:-}"
DEFAULT_TRUST_PATTERN="Trust this folder|Is this a project you created or one you trust|Do you trust the contents of this project"
TRUST_PATTERN="${TRUST_PATTERN:-$DEFAULT_TRUST_PATTERN}"
AGY_FALLBACK_PATTERN='conflicts with --effort|is not supported for model'
ADDDIR_PATTERN='Adding a new directory'

# 所有腳本的 tmux 都經過這裡：設了 TMUX_SOCKET 就用獨立的 tmux server（-L），
# 不會碰到使用者自己的 tmux。使用者要看畫面：tmux -L <TMUX_SOCKET> attach -t <session>
tmux() {
  if [ -n "$TMUX_SOCKET" ]; then command tmux -L "$TMUX_SOCKET" "$@"; else command tmux "$@"; fi
}
EVENTS="$TEAM_STATE/EVENTS.log"

# 子行程（tmux pane 裡的引擎、agent 呼叫的 bin/event）要讀同一份設定與工作線
TEAM_ENV="$(cd "$(dirname "$ENV_FILE")" && pwd)/$(basename "$ENV_FILE")"
export TEAM_ROOT TEAM_STATE PROJ_ROOT TMUX_SESSION TMUX_SESSION_BASE TEAM_WS LOGS TEAM_ENV AGY_HOOKS_FILE
if [ -n "${_AITS_WS_DERIVED:-}" ]; then export _AITS_WS_DERIVED; fi

need_proj_root() {
  [ -n "$PROJ_ROOT" ] || die "team.env 未設定 PROJ_ROOT"
  [ -d "$PROJ_ROOT" ] || die "PROJ_ROOT 不存在：$PROJ_ROOT"
}

need_state() {
  [ -d "$TEAM_STATE" ] || die "TEAM_STATE 不存在：${TEAM_STATE}（先跑 bin/init-state）"
}

# ---- agent → tmux 目標（支援新式 @role pane 與舊式同名 window）----
# 新式：在 =$TMUX_SESSION 的 pane 中依 pane 選項 @role=<agent> 找回 pane_id（%N）。
# 舊式退路（相容升級前以角色命名的 window）：若找不到 @role pane，退回檢查同名 window，回傳 =session:=window。
# session／window 一律用 = 精確比對：避免預設前綴比對誤中（例：team 誤中 team-x、a-rd 誤中 a-rd2）。
agent_target() {
  local id
  id="$({ tmux list-panes -s -t "=$TMUX_SESSION" -F '#{pane_id}|#{@role}' 2>/dev/null || true; } |
    awk -F'|' -v r="$1" '$2 == r { print $1; exit }')"
  if [ -n "$id" ]; then
    echo "$id"
    return 0
  fi
  if { tmux list-windows -t "=$TMUX_SESSION" -F '#{window_name}' 2>/dev/null || true; } | grep -qxF -- "$1"; then
    echo "=$TMUX_SESSION:=$1"
    return 0
  fi
  return 1
}

agent_exists() { agent_target "$1" >/dev/null; }
tgt() { agent_target "$1" || echo "=$TMUX_SESSION:=__none__"; }

# 本 session 的所有 agent（新式 pane 的 @role ＋ 舊式 *-rd window，去重）
session_agents() {
  {
    tmux list-panes -s -t "=$TMUX_SESSION" -F '#{@role}' 2>/dev/null | awk 'NF' || true
    tmux list-windows -t "=$TMUX_SESSION" -F '#{window_name}' 2>/dev/null | grep -- '-rd$' || true
  } | sort -u
}

# 唯讀角色（bin/review、bin/logic）的進度窗格：在 agents window 開一個 pane 跑 tail -F，只給人看。
# - 不設 @role／@engine（只設 @viewer），所以 session_agents、agent_target、專案鎖與 bin/watch 都不會把它當 agent。
# - 盡力而為：tmux 不可用或開不成時只印警告，絕不影響查核／審查本身。
# - 用法：pane_id="$(viewer_open <名稱> <log 檔> <工作目錄>)"；結束後 viewer_close "$pane_id"（留 VIEWER_LINGER 秒再關）。
# - pane 自己盯著開它的腳本（$$）：腳本結束再等 VIEWER_LINGER 秒就自行結束。
#   viewer_close 的背景 kill 只是補強：經 bin/wsl 執行時，wsl.exe 一結束那個背景程序也會被砍掉。
# - 窗格由 bin/_viewer.awk 過濾（claude／codex 只顯示思考；agy 不輸出思考，改顯示工具動作與進度文字）；log 檔本身不過濾。
VIEWER_LINGER="${VIEWER_LINGER:-30}"
viewer_open() {
  local name="$1" f="$2" cwd="$3" engine="${4:-}" win="=$TMUX_SESSION:=$AGENTS_WIN" t cmd
  command -v tmux >/dev/null 2>&1 || return 0
  : >"$f" 2>/dev/null || return 0
  # tail 與等待迴圈包在同一個 { } 裡接到 awk：tail 被 kill、群組結束後 awk 才會讀到 EOF 收尾。
  cmd="{ tail -n +1 -F $(printf '%q' "$f") 2>/dev/null & t=\$!; while kill -0 $$ 2>/dev/null; do sleep 2; done; sleep $(printf '%q' "$VIEWER_LINGER"); kill \$t 2>/dev/null; } | awk -v engine=$(printf '%q' "$engine") -f $(printf '%q' "$TEAM_ROOT/bin/_viewer.awk")"
  if ! tmux has-session -t "=$TMUX_SESSION" 2>/dev/null; then
    t="$(tmux new-session -d -P -F '#{pane_id}' -s "$TMUX_SESSION" -n "$AGENTS_WIN" -x 240 -y 64 -c "$cwd" "$cmd" 2>/dev/null)" || return 0
    tmux set-option -w -t "$win" pane-border-status top 2>/dev/null || true
  elif ! { tmux list-windows -t "=$TMUX_SESSION" -F '#{window_name}' 2>/dev/null || true; } | grep -qxF -- "$AGENTS_WIN"; then
    t="$(tmux new-window -d -P -F '#{pane_id}' -t "=$TMUX_SESSION:" -n "$AGENTS_WIN" -c "$cwd" "$cmd" 2>/dev/null)" || return 0
    tmux set-option -w -t "$win" pane-border-status top 2>/dev/null || true
  else
    t="$(tmux split-window -d -P -F '#{pane_id}' -t "$win" -c "$cwd" "$cmd" 2>/dev/null)" || return 0
    tmux select-layout -t "$win" "$TEAM_LAYOUT" >/dev/null 2>&1 || true
  fi
  tmux set-option -w -t "$win" pane-border-format "$PANE_BORDER_FORMAT" 2>/dev/null || true
  tmux set-option -p -t "$t" @viewer "$name" 2>/dev/null || true
  echo "$t"
}
# 留一會兒讓人看到最後輸出再關；背景執行，不擋腳本結束。
viewer_close() {
  [ -n "${1:-}" ] || return 0
  ( sleep "$VIEWER_LINGER"; tmux kill-pane -t "$1" >/dev/null 2>&1 || true ) >/dev/null 2>&1 &
}

# 檢查同 tmux server 上屬於同一 TMUX_SESSION_BASE 的其他工作線，是否有同角色的非 shell 程式正在跑；
# 有就印出該 session 名。
role_live_elsewhere() {
  { tmux list-panes -a -F '#{session_name}|#{window_name}|#{@role}|#{pane_current_command}' 2>/dev/null || true; } |
    awk -F'|' -v r="$1" -v me="$TMUX_SESSION" -v base="$TMUX_SESSION_BASE" '
      ($1 == base || substr($1, 1, length(base) + 1) == base "-") &&
      $1 != me &&
      ($3 == r || ($3 == "" && $2 == r)) &&
      $4 !~ /^-?(zsh|bash|sh|fish)$/ { print $1; exit }'
}

# 引擎查詢：讀 pane 選項 @engine；空值時退回讀 window 選項 @engine（相容舊式 window）；仍空預設 codex
pane_engine() {
  local t v
  t="$(tgt "$1")"
  v="$(tmux show-options -pqv -t "$t" @engine 2>/dev/null || true)"
  [ -n "$v" ] || v="$(tmux show-options -wqv -t "$t" @engine 2>/dev/null || true)"
  echo "${v:-codex}"
}

# 各引擎畫面字樣（codex 保留 team.env 自訂的 WORKING_PATTERN / APPROVAL_PATTERN）
working_pat() {
  case "$1" in
    claude) echo 'esc to interrupt' ;;
    # agy：工作中時行首是點字 spinner；不可用 esc to cancel（停在核准畫面時它也在最底行）
    agy)    echo '⣾|⣽|⣻|⢿|⡿|⣟|⣯|⣷' ;;
    *)      printf '%s\n' "$WORKING_PATTERN" ;;
  esac
}

approval_pat() {
  case "$1" in
    claude) echo 'Do you want to proceed|This command requires approval' ;;
    # [?] 不用 \?：pane_waiting_on 經 awk -v 傳入，\? 會出警告
    agy)    echo 'Requesting permission for|Run this command[?]|Allow access to this file[?]' ;;
    *)      printf '%s\n' "$APPROVAL_PATTERN" ;;
  esac
}

# 抓 agent 目前畫面（只抓可見區，避免舊捲動內容誤判）
pane() { tmux capture-pane -p -t "$(tgt "$1")" 2>/dev/null; }
pane_tail() { { pane "$1" || true; } | { grep -v '^[[:space:]]*$' || true; } | tail -n "${2:-15}"; }

# agent pane 的前景程式是不是 shell（= 引擎已退出）。
# 前提：bin/_launch 用 exec 啟動引擎，否則前景會是 bash 腳本而誤判。
pane_is_shell() {
  local cmd
  cmd="$(tmux display-message -p -t "$(tgt "$1")" '#{pane_current_command}' 2>/dev/null || true)"
  case "$cmd" in
    zsh|bash|sh|fish|-zsh|-bash|-sh|-fish) return 0 ;;
    *) return 1 ;;
  esac
}

# 畫面底部（最後 15 個非空行）是否「正停在」某提示：
# 提示字樣必須出現，且出現在最後一個該引擎的工作中字樣之後（舊提示留在畫面上不算）。
pane_waiting_on() {
  local w
  w="$(working_pat "$(pane_engine "$1")")"
  pane_tail "$1" 15 | awk -v p="$2" -v w="$w" '
    $0 ~ p { lp = NR } $0 ~ w { lw = NR }
    END { exit !(lp > 0 && lp > lw) }'
}

# 畫面底部（最後 8 個非空行）是否出現該引擎的工作中字樣
pane_working() {
  local w
  w="$(working_pat "$(pane_engine "$1")")"
  pane_tail "$1" 8 | grep -Eq -- "$w"
}

# agy 的 ai-team-state hook 是否已註冊：解析 $AGY_HOOKS_FILE 的 "ai-team-state-gate" 項目，
# 其中某個 command hook 的參數（shlex 拆解後）指向本框架的 bootstrap/agy-gate.py 才算。
# 不比對 JSON 原文：install-agy-hook.sh 以 shlex.quote 寫入，路徑含單引號時原文不連續。
# 未註冊就 die（bin/spawn-agent、bin/_launch 共用）。
need_agy_hook() {
  local gate="$TEAM_ROOT/bootstrap/agy-gate.py"
  command -v python3 >/dev/null || die "找不到 python3（agy 的 hook 需要）"
  python3 -I - "$AGY_HOOKS_FILE" "$gate" <<'EOF' ||
import json, os, shlex, sys
dst, gate = sys.argv[1], os.path.realpath(sys.argv[2])
try:
    with open(dst, encoding="utf-8") as f:
        cfg = json.load(f)
    for entry in cfg["ai-team-state-gate"]["PreToolUse"]:
        for h in entry.get("hooks", []):
            if h.get("type") == "command" and any(
                os.path.realpath(a) == gate for a in shlex.split(h.get("command", ""))
            ):
                sys.exit(0)
except Exception:
    pass
sys.exit(1)
EOF
    die "agy 的 ai-team-state hook 尚未註冊於 ${AGY_HOOKS_FILE}。請先執行：bash \"$TEAM_ROOT/bootstrap/install-agy-hook.sh\""
}

# 事件 agent 欄：有 TEAM_WS 時回傳 <role>@<TEAM_WS>，沒有時回傳 <role>
ws_agent() {
  if [ -n "$TEAM_WS" ]; then echo "${1}@${TEAM_WS}"; else echo "$1"; fi
}

# 檢查 effort 參數：
#   check_effort <effort>           等同 codex（非空且只允許英數與 - _，不寫死白名單）
#   check_effort <engine> <effort>  claude／agy 僅允許 low|medium|high|xhigh|max；codex 同上
check_effort() {
  local engine effort
  if [ $# -ge 2 ]; then
    engine="$1"
    effort="$2"
  else
    engine="codex"
    effort="${1:-}"
  fi
  [ -n "$effort" ] || die "未指定 effort（必須先問使用者，不可省略）"
  case "$engine" in
    claude|agy)
      case "$effort" in
        low|medium|high|xhigh|max) ;;
        *) die "$engine 的 effort 只能是 low/medium/high/xhigh/max：$effort" ;;
      esac
      ;;
    codex)
      case "$effort" in
        *[!A-Za-z0-9_-]*) die "effort 只能含英數、-、_：$effort" ;;
      esac
      ;;
    *) die "引擎只能是 codex、claude 或 agy：$engine" ;;
  esac
}

# check_agy_model <模型> <effort>：agy 沒有這個組合就 die（bin/spawn-agent、bin/review、bin/logic 共用）。
# 互動模式的 agy 遇到不存在的模型或不相容的 effort 不會退出，而是換成別的模型繼續跑，所以啟動前先查清單。
check_agy_model() {
  local model="$1" effort="$2" raw models hint
  raw="$("$AGY_BIN" models 2>/dev/null)" ||
    die "agy models 失敗（未登入？請先執行 $AGY_BIN 登入）"
  models="$(printf '%s\n' "$raw" | awk '{print $1}')"
  if ! printf '%s\n' "$models" | grep -qxF -- "${model}-${effort}"; then
    hint="$(printf '%s\n' "$models" | grep -E -- '-(low|medium|high|xhigh|max)$' |
      sed -E 's/-(low|medium|high|xhigh|max)$/ \1/' |
      awk '{e[$1]=e[$1] (e[$1]?"/":"") $2} END{for (m in e) print "  " m "：" e[m]}' | sort || true)"
    die "agy 沒有 ${model} 的 ${effort} 版本（模型名稱不要帶 effort）。可用的組合：
$hint"
  fi
}

# ---- claude 帳號 ----
# 引擎參數可以寫 claude-<帳號>，用 $HOME/.claude-<帳號> 當 CLAUDE_CONFIG_DIR（每個帳號各自登入、額度分開）。
# 只寫 claude 時，帳號依序取 CLAUDE_ACCOUNT_FILE 的內容、CLAUDE_ACCOUNT；都空就不指定（用 claude 的預設設定目錄）。

# is_claude_engine <引擎參數>：claude 或 claude-<帳號>
is_claude_engine() { case "$1" in claude|claude-?*) return 0 ;; *) return 1 ;; esac; }

# claude_account <引擎參數>：印出帳號（可能是空字串）
claude_account() {
  local a=""
  case "$1" in
    claude-?*) a="${1#claude-}" ;;
    claude)
      if [ -n "$CLAUDE_ACCOUNT_FILE" ] && [ -r "$CLAUDE_ACCOUNT_FILE" ]; then
        a="$(tr -d '[:space:]' < "$CLAUDE_ACCOUNT_FILE")"
      fi
      a="${a:-$CLAUDE_ACCOUNT}"
      ;;
  esac
  printf '%s\n' "$a"
}

# claude_config_dir <帳號>：印出該帳號的設定目錄；帳號空字串就印空字串。目錄不存在就 die。
claude_config_dir() {
  [ -n "$1" ] || { echo ""; return 0; }
  case "$1" in
    -*|*[!a-z0-9-]*) die "claude 帳號只能含小寫英數與 -：$1" ;;
  esac
  local d="$HOME/.claude-$1"
  [ -d "$d" ] || die "claude 帳號 $1 的設定目錄不存在：${d}（請使用者先執行 CLAUDE_CONFIG_DIR=$d $CLAUDE_BIN 登入）"
  printf '%s\n' "$d"
}

# ---- claude agent 額外可讀的目錄 ----
# agent_read_dirs：把 AGENT_READ_DIRS 展開成絕對路徑，一行一個；不存在的目錄警告後略過。
# 這些目錄是唯讀參考資料：bin/_launch 對 claude 開發 agent 加 --add-dir 並自動 deny 寫入；
# bin/review、bin/logic 的 claude／agy 本來就寫不了檔，直接加 --add-dir（ro_engine_prepare）。
# 不可等於或包含 TEAM_STATE（agent 要寫 handoff）、PROJ_ROOT 本身。
agent_read_dirs() {
  local d rest="$AGENT_READ_DIRS"
  while [ -n "$rest" ]; do
    d="${rest%%:*}"
    case "$rest" in *:*) rest="${rest#*:}" ;; *) rest="" ;; esac
    [ -n "$d" ] || continue
    case "$d" in /*) ;; *) d="$PROJ_ROOT/$d" ;; esac
    d="${d%/}"
    if [ ! -d "$d" ]; then
      warn "AGENT_READ_DIRS 的目錄不存在，略過：$d"
      continue
    fi
    case "$TEAM_STATE/" in "$d"/*) die "AGENT_READ_DIRS 不可包含 TEAM_STATE：$d" ;; esac
    [ "$d" != "${PROJ_ROOT%/}" ] || die "AGENT_READ_DIRS 不可是 PROJ_ROOT 本身：$d"
    printf '%s\n' "$d"
  done
}

# ---- 唯讀角色的 OS 沙箱（bin/review、bin/logic 的 claude／agy 共用；codex 用它自己的 -s read-only）----
# pasta（網路隔離）包 bwrap（檔案系統唯讀）包引擎。由 OS 保證唯讀，裡面才可以開放 shell 給引擎跑 git。
#
# 保證：本機檔案系統除了引擎的登入檔都寫不進去（/tmp 與引擎設定目錄是用完即丟的 tmpfs）。
# 不保證：
# - 沙箱能連外，擋不住對外部服務的寫入。
# - 隔離的是主機 loopback（127.0.0.1）；監聽所有介面（0.0.0.0）的主機服務仍可經其他介面位址連到。
# - $HOME、/tmp、/run 以外的檔案都讀得到，包含 WSL 的 /mnt/c。
#
# 每個參數擋的東西（有些互為備援，仍要全部保留）：
# - pasta：只用 bwrap 會共用主機網路，連得到只開在 127.0.0.1 的 Docker API（等同 root，可寫整個磁碟）。
#   --no-map-gw 與 -t／-u／-T／-U none 關掉所有通往主機 loopback 的對應。
# - --unshare-user --uid --gid、--cap-drop ALL：pasta 內 uid 是 0，bwrap 預設會保留 capability，
#   沙箱內就能 remount 成可寫，或 umount 掉下面的遮蓋。
# - /init 蓋成 /dev/null：WSL interop 靠它執行 cmd.exe，會在沙箱外寫檔。
# - /run、/mnt/wslg、/tmp 蓋成 tmpfs：docker、dbus、interop、WSLg、tmux 的 unix socket 在這裡，唯讀掛載擋不住連線。
# - --unshare-pid：不能經 /proc/<pid>/root 走到主機的掛載。--new-session：不能對終端機塞輸入。
# - $HOME 蓋掉，只綁回需要的：沙箱能連外，不給它讀 ssh 金鑰、其他帳號的登入檔，也不能拿使用者憑證 git push。
# - 不可加 --disable-userns：agy 自己要再開一層 user namespace，加了它所有指令都失敗。
RO_SANDBOX=()      # 沙箱的指令前綴；空的 = 沒有沙箱
RO_SANDBOX_WHY=""  # 沙箱不可用的原因
RO_GIT_GUARDED=0   # 1 = 沙箱 PATH 已掛入 git wrapper（擋掉無路徑限制的 diff／ls-files／status／merge-base）
_RO_ARGS=()        # 組裝中的 bwrap 參數
_RO_MASKS=()       # 被 tmpfs 蓋掉的目錄（實體路徑）
_RO_MOUNTS=()      # 收集中的掛載，每筆「目的地<TAB>動作<TAB>來源」，由 _ro_mount_args 排序後套用
_RO_HOME=""        # $HOME 的實體路徑

# _ro_under <路徑> [目錄...]：路徑是否等於或位於任一目錄底下
_ro_under() {
  local p="$1" d
  shift
  for d in "$@"; do
    case "$p/" in "$d"/*) return 0 ;; esac
  done
  return 1
}

# _ro_mount <動作> <目的地> [來源]：登記一筆掛載，先後不拘。動作：tmpfs、ro-bind、bind、symlink
_ro_mount() { _RO_MOUNTS+=("$2"$'\t'"$1"$'\t'"${3:-}"); }

# _ro_mask <實體路徑>：登記要蓋掉的目錄。全部登記完才可以呼叫 _ro_bind。
_ro_mask() {
  _RO_MASKS+=("$1")
  _ro_mount tmpfs "$1"
}

# _ro_link <絕對路徑> <實體路徑>：路徑經過 symlink、而且 symlink 會被蓋掉時補回
_ro_link() {
  local p="$1"
  case "$p" in "$HOME"/*) p="$_RO_HOME${p#"$HOME"}" ;; esac
  if [ "$p" != "$2" ] && _ro_under "$p" "${_RO_MASKS[@]}"; then _ro_mount symlink "$p" "$2"; fi
}

# _ro_bind <絕對路徑>：檔案或目錄落在被蓋掉的範圍時唯讀綁回。
# 它本身就是要蓋掉的目錄（例：PROJ_ROOT=$HOME）時，綁回等於沒蓋，回傳 1。
_ro_bind() {
  local real m
  real="$(readlink -f -- "$1")" || { RO_SANDBOX_WHY="路徑不存在：$1"; return 1; }
  for m in "${_RO_MASKS[@]}"; do
    if [ "$real" = "$m" ]; then RO_SANDBOX_WHY="$1 就是沙箱要蓋掉的目錄 $m"; return 1; fi
  done
  if _ro_under "$real" "${_RO_MASKS[@]}"; then _ro_mount ro-bind "$real" "$real"; fi
  _ro_link "$1" "$real"
}

# _ro_mount_args：把 _RO_MOUNTS 依路徑排序後加進 _RO_ARGS。
# 後掛的會蓋住先掛的，排序後父目錄一定在子目錄前面，所以重疊時永遠是較深的那一筆生效：
# 設定目錄在 PROJ_ROOT 裡仍然是蓋掉的，專案在設定目錄裡也仍然看得到。
_ro_mount_args() {
  local dst op src i last sorted
  local done_dst=() done_op=()
  sorted="$(printf '%s\n' "${_RO_MOUNTS[@]}" | LC_ALL=C sort -u)"
  while IFS=$'\t' read -r dst op src; do
    case "$op" in
      tmpfs) _RO_ARGS+=(--tmpfs "$dst") ;;
      ro-bind|bind) _RO_ARGS+=("--$op" "$src" "$dst") ;;
      symlink)   # 最近的上層是綁回的目錄時，原本的 symlink 已經在裡面
        last=""
        for ((i = 0; i < ${#done_dst[@]}; i++)); do
          if _ro_under "$dst" "${done_dst[$i]}"; then last="${done_op[$i]}"; fi
        done
        [ "$last" != tmpfs ] || _RO_ARGS+=(--symlink "$src" "$dst")
        ;;
      *) RO_SANDBOX_WHY="路徑含有 tab 或換行，無法處理：$dst"; return 1 ;;
    esac
    done_dst+=("$dst")
    done_op+=("$op")
  done <<EOF
$sorted
EOF
}

# _ro_need_git_guard <claude|agy> <目錄...>：是否需要在唯讀沙箱內停用無路徑限制的全倉 git 掃描。
# agy 啟動時會對 cwd 與每個 --add-dir 在背景執行無逾時取消的 git merge-base／diff HEAD／ls-files，
# 在 WSL 掃 /mnt/<碟>/ 大專案會卡住數分鐘並壓迫 9p。
# RO_GIT_GUARD=1 強制啟用（供測試）、0 強制停用；未設時只在 WSL＋agy＋任一目錄落在 /mnt/[a-z]/* 時啟用。
_ro_need_git_guard() {
  local engine="$1" d
  shift
  case "${RO_GIT_GUARD:-}" in
    1) return 0 ;;
    0) return 1 ;;
  esac
  [ "$engine" = agy ] || return 1
  [ -e /init ] || command -v wslpath >/dev/null 2>&1 || return 1
  for d in "$@"; do
    case "$d" in /mnt/[a-z]/*) return 0 ;; esac
  done
  return 1
}

# ro_sandbox <claude|agy> <引擎執行檔的絕對路徑> <cwd> [其他要讀的目錄...]
# 組出 RO_SANDBOX 並試跑一次。不可用時回傳 1，原因在 RO_SANDBOX_WHY，RO_SANDBOX 是空的。
ro_sandbox() {
  local engine="$1" bin="$2" cwd="$3" d cfg cfg_real login resolv src
  shift 2   # 剩下的 "$@" = cwd 與其他要讀的目錄
  RO_SANDBOX=() RO_SANDBOX_WHY="" RO_GIT_GUARDED=0 _RO_ARGS=() _RO_MASKS=() _RO_MOUNTS=()
  for d in bwrap pasta; do
    command -v "$d" >/dev/null 2>&1 ||
      { RO_SANDBOX_WHY="找不到 ${d}（Linux 套件 bubblewrap、passt；macOS 沒有）"; return 1; }
  done
  _RO_HOME="$(readlink -f -- "$HOME")" || { RO_SANDBOX_WHY="HOME 不存在：$HOME"; return 1; }

  _RO_ARGS=(--ro-bind / / --dev /dev --proc /proc)
  if [ -e /init ]; then _RO_ARGS+=(--ro-bind /dev/null /init); fi

  # 要蓋掉的目錄。引擎設定目錄也蓋掉，只把登入檔綁成可寫：改不到、也讀不到使用者的設定、hook、skill。
  for d in /tmp /run /mnt/wslg "$_RO_HOME"; do
    [ ! -d "$d" ] || _ro_mask "$d"
  done
  if [ "$engine" = claude ]; then
    cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
    login=".credentials.json"
  else
    cfg="$HOME/.gemini"
    login="antigravity-cli/antigravity-oauth-token"
  fi
  cfg_real="$(readlink -f -- "$cfg")" || { RO_SANDBOX_WHY="引擎設定目錄不存在：$cfg"; return 1; }
  if _ro_under "$_RO_HOME" "$cfg_real"; then RO_SANDBOX_WHY="引擎設定目錄等於或包含 HOME：$cfg"; return 1; fi
  _ro_mask "$cfg_real"
  _ro_link "$cfg" "$cfg_real"
  # 登入檔要可寫：token 更新會輪替，寫不回去會讓使用者被登出。不存在就不綁也不建立（可能用環境變數登入）。
  if [ -f "$cfg_real/$login" ]; then
    _ro_mount bind "$cfg_real/$login" "$(readlink -f -- "$cfg_real/$login")"
  fi

  # PROJ_ROOT 只是讓引擎能對照其他專案：它是 $HOME 這類不能綁回的目錄時略過，cwd 仍會個別綁回
  if [ -n "$PROJ_ROOT" ]; then _ro_bind "$PROJ_ROOT" || RO_SANDBOX_WHY=""; fi
  for d in "$@" "$TEAM_ROOT" "$TEAM_STATE" "$bin"; do
    _ro_bind "$d" || return 1
  done
  for d in "$@"; do   # git worktree、submodule 的 .git 在別處，不綁回就不能跑 git
    d="$(cd "$d" && d="$(git rev-parse --git-common-dir 2>/dev/null)" && cd "$d" && pwd)" || continue
    _ro_bind "$d" || return 1
  done
  for d in "$HOME/.gitconfig" "$HOME/.config/git"; do
    [ -e "$d" ] || continue
    _ro_bind "$d" || return 1
  done
  if [ -e "$HOME/.config/git/credentials" ]; then   # git credential store 的密碼檔
    _ro_mount ro-bind "$(readlink -f -- "$HOME/.config/git/credentials")" /dev/null
  fi
  # /etc/resolv.conf 指到 /run 底下時（systemd-resolved）綁回。stub 版寫的是 127.0.0.53，
  # 網路隔離後連不到，所以內容改用列出上游 DNS 的那一份。
  resolv="$(readlink -f /etc/resolv.conf || true)"
  if [ -f "$resolv" ] && _ro_under "$resolv" "${_RO_MASKS[@]}"; then
    src="$resolv"
    case "$resolv" in
      */stub-resolv.conf) [ ! -f "${resolv%/*}/resolv.conf" ] || src="${resolv%/*}/resolv.conf" ;;
    esac
    _ro_mount ro-bind "$resolv" "$src"
  fi
  _ro_mount_args || return 1
  # $HOME 的掛載點都建好後改成唯讀：寫進去直接失敗，不會看似成功卻消失。設定目錄是另一個掛載，仍可寫。
  _RO_ARGS+=(--remount-ro "$_RO_HOME")

  # 指向主機 socket 或本身就是憑證的環境變數。GIT_CONFIG_* 要保留（WSL 的換行設定靠它）。
  for d in WSL_INTEROP WSLENV TMUX TMUX_PANE DBUS_SESSION_BUS_ADDRESS XDG_RUNTIME_DIR DISPLAY WAYLAND_DISPLAY \
    SSH_AUTH_SOCK DOCKER_HOST CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN GH_TOKEN GITHUB_TOKEN; do
    _RO_ARGS+=(--unsetenv "$d")
  done
  _RO_ARGS+=(--setenv TMPDIR /tmp)
  # 沒指定帳號時 claude 會寫 $HOME/.claude.json，但 $HOME 唯讀；明講設定目錄後改寫在裡面，登入檔位置不變
  if [ "$engine" = claude ]; then _RO_ARGS+=(--setenv CLAUDE_CONFIG_DIR "$cfg"); fi
  if _ro_need_git_guard "$engine" "$@" "$TEAM_ROOT" "$TEAM_STATE" ${PROJ_ROOT:+"$PROJ_ROOT"}; then
    if [ -x "$TEAM_ROOT/bin/_ro-git-bin/git" ]; then
      RO_GIT_GUARDED=1
      _RO_ARGS+=(--setenv PATH "$TEAM_ROOT/bin/_ro-git-bin:$PATH")
    fi
  fi

  # 主機沒有 IPv6 預設路由（WSL 常見，只有 link-local）時 pasta 會印「No routable interface for IPv6」，
  # --quiet 也擋不掉，會蓋住進度窗格；這時只開 IPv4（反正 IPv6 也連不出去）。
  local ip4=()
  awk '$1 == "00000000000000000000000000000000" && $2 == "00" && $10 != "lo" { f = 1 } END { exit !f }' \
    /proc/net/ipv6_route 2>/dev/null || ip4=(-4)
  RO_SANDBOX=(pasta --config-net --no-map-gw -t none -u none -T none -U none --quiet ${ip4[@]+"${ip4[@]}"} --
    bwrap "${_RO_ARGS[@]}"
    --unshare-user --uid "$(id -u)" --gid "$(id -g)" --cap-drop ALL
    --unshare-pid --unshare-ipc --new-session --die-with-parent --chdir "$cwd")
  if ! _ro_probe "$bin" "$@" "$TEAM_ROOT" "$TEAM_STATE" "$HOME"; then
    RO_SANDBOX=()
    return 1
  fi
}

# _ro_probe <引擎執行檔> <目錄...>：用 RO_SANDBOX 實際跑一次。每個目錄都要看得到但寫不進去、
# WSL 的 Windows 程式跑不起來、引擎啟動得了，才算可用；namespace 被系統關掉也會在這裡失敗。
# 寫得進去就是沙箱失效，直接判定不可用。探測檔由沙箱內剛建立它的那一步自己刪掉（set -C 保證不會動到既有檔案）。
_ro_probe() {
  local out
  # shellcheck disable=SC2016
  out="$("${RO_SANDBOX[@]}" /bin/sh -c '
    bin="$1" probe="$2"; shift 2
    set -C
    for d in "$@"; do
      [ -d "$d" ] || { echo "沙箱內看不到 $d"; exit 1; }
      if (: > "$d/$probe") 2>/dev/null; then
        rm -f -- "${d:?}/${probe:?}"
        echo "沙箱內寫得進 $d"; exit 1
      fi
    done
    for c in cmd.exe /mnt/c/Windows/System32/cmd.exe; do
      if command -v "$c" >/dev/null 2>&1 && "$c" /c exit 0 >/dev/null 2>&1; then echo "沙箱內跑得動 $c"; exit 1; fi
    done
    "$bin" --version >/dev/null 2>&1 || { echo "引擎在沙箱內啟動失敗：$bin --version"; exit 1; }
    echo ok' sh "$1" ".ro-sandbox-probe.$$.$RANDOM" "${@:2}" </dev/null 2>&1)" || true
  out="$(printf '%s\n' "$out" | tail -1)"
  [ "$out" != ok ] || return 0
  RO_SANDBOX_WHY="試跑失敗：${out:-沒有輸出}"
  return 1
}

# ro_engine_prepare <claude|agy> <模型> <effort> <cwd> [其他專案目錄...]：開跑前的檢查與準備，結果給 ro_engine_run 用
# - 沙箱可用：RO_SANDBOX 有值，引擎有 shell，可跑唯讀 git。
# - 沙箱不可用：claude 警告後退回只有 Read／Grep／Glob（RO_SANDBOX 為空）；agy 沒有這種模式，直接拒絕。
#   不提供「沒有沙箱但開放 shell」的選項。
# prompt 裡給沙箱內引擎的說明
RO_SHELL_LINE="你有 shell，但在唯讀沙箱裡：可以執行讀取類指令與唯讀的 git（status／diff／log／show／blame），除了 /tmp 都寫不進去。"
RO_SHELL_LINE_GIT_GUARD="你有 shell，但在唯讀沙箱裡：可以執行讀取類指令與 git log／show／blame／rev-parse，以及帶「-- <路徑>」的 git diff／status；不限路徑的全倉 git status／diff／ls-files／merge-base 已停用（避免掃描 Windows 磁碟），除了 /tmp 都寫不進去。"
RO_ENGINE_BIN=""   # 引擎執行檔的絕對路徑
RO_ADD_DIRS=()     # 引擎的 --add-dir 參數
ro_engine_prepare() {
  local engine="$1" model="$2" effort="$3" name d dirs_out
  local dirs=()
  shift 3
  if [ "$engine" = claude ]; then name="$CLAUDE_BIN"; else name="$AGY_BIN"; fi
  RO_ENGINE_BIN="$(command -v "$name")" || die "找不到 ${engine}：$name"
  case "$RO_ENGINE_BIN" in /*) ;; *) RO_ENGINE_BIN="$PWD/$RO_ENGINE_BIN" ;; esac

  RO_ADD_DIRS=(--add-dir "$TEAM_STATE" --add-dir "$TEAM_ROOT")
  dirs_out="$(agent_read_dirs)" || exit 1
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    dirs+=("$d")
    RO_ADD_DIRS+=(--add-dir "$d")
  done <<EOF
$dirs_out
EOF

  if ! ro_sandbox "$engine" "$RO_ENGINE_BIN" "$@" ${dirs[@]+"${dirs[@]}"}; then
    [ "$engine" = claude ] ||
      die "唯讀沙箱不可用，拒絕執行 ${engine}（它只能在沙箱內當唯讀角色）：${RO_SANDBOX_WHY}。請先排除原因，或改用 codex／claude"
    warn "唯讀沙箱不可用：${RO_SANDBOX_WHY}。claude 退回只有 Read／Grep／Glob 的模式，不能跑 git"
  fi
  if [ "$engine" = agy ]; then check_agy_model "$model" "$effort"; fi
}

# ro_engine_run <claude|agy> <模型> <effort> <cwd> <prompt>：執行引擎，報告在 stdout。要先呼叫 ro_engine_prepare。
ro_engine_run() {
  local engine="$1" model="$2" effort="$3" cwd="$4" prompt="$5"
  local tools=(--tools Read,Grep,Glob)
  if [ "$engine" = agy ]; then
    [ ${#RO_SANDBOX[@]} -gt 0 ] || die "agy 只能在唯讀沙箱內執行"
    # agy -p 也是跑完才一次輸出；改用 stream-json，由 _AGY_STREAM_PY 把每一步印到 stderr、最後的回覆印到 stdout。
    # agy 自己的 stderr（換模型的警告）照舊直接進 log，AGY_FALLBACK_PATTERN 的判斷不受影響。
    # --output-format 要放在 -p 前面：-p 會把緊接的下一個參數當 prompt。
    if ! command -v python3 >/dev/null 2>&1; then
      "${RO_SANDBOX[@]}" "$RO_ENGINE_BIN" --model "$model" --effort "$effort" "${RO_ADD_DIRS[@]}" -p "$prompt" </dev/null
      return
    fi
    local arc=()
    "${RO_SANDBOX[@]}" "$RO_ENGINE_BIN" --model "$model" --effort "$effort" --output-format stream-json \
      "${RO_ADD_DIRS[@]}" -p "$prompt" </dev/null | python3 -I -c "$_AGY_STREAM_PY"
    arc=("${PIPESTATUS[@]}")
    if [ "${arc[0]}" -ne 0 ]; then return "${arc[0]}"; fi
    return "${arc[1]}"
  fi
  if [ ${#RO_SANDBOX[@]} -gt 0 ]; then tools=(--tools Bash,Read,Grep,Glob --allowedTools Bash); fi
  # claude -p 跑完才一次輸出，進度窗格（stderr → log）會一直空白；改用 stream-json，
  # 由 _CLAUDE_STREAM_PY 把每一步印到 stderr、最後的回覆印到 stdout。沒有 python3 時照舊（看不到進度）。
  local stream=() rc=()
  # showThinkingSummaries：沒開的話 thinking 是空的，進度只看得到工具呼叫
  if command -v python3 >/dev/null 2>&1; then
    stream=(--output-format stream-json --verbose --settings '{"showThinkingSummaries":true}')
  fi
  # prompt 放在 -- 之後，以免被 --allowedTools、--add-dir 吃掉
  (cd "$cwd" &&
    ${RO_SANDBOX[@]+"${RO_SANDBOX[@]}"} "$RO_ENGINE_BIN" -p ${stream[@]+"${stream[@]}"} --model "$model" --effort "$effort" \
      --restricted "${tools[@]}" --strict-mcp-config --permission-prompts none --no-session-persistence \
      "${RO_ADD_DIRS[@]}" -- "$prompt") </dev/null |
    if [ ${#stream[@]} -gt 0 ]; then python3 -I -c "$_CLAUDE_STREAM_PY"; else cat; fi
  rc=("${PIPESTATUS[@]}")
  if [ "${rc[0]}" -ne 0 ]; then return "${rc[0]}"; fi
  return "${rc[1]}"
}

# claude 的 stream-json（stdin）→ 進度摘要（stderr）＋最後的回覆（stdout）。
# 沒有 result 事件或 result 是錯誤時結束碼 1；不是 JSON 的行原樣轉到 stderr。
# result 的 usage 是整次執行各回合的累計（2026-12-14 實測），input_tokens 不含快取；有用量時在結束行後面
# 多印一行「== 用量：tok=<輸入>/<快取讀取>/<快取寫入>/<輸出>」，由 ro_usage 取出；result 的 modelUsage 有模型名稱時，
# 再印一行「== 模型：<名稱>」（--model 給的可能是 opus 這類別名），由 ro_model 取出。
_CLAUDE_STREAM_PY='
import json, sys
def say(s):
    sys.stderr.write(s + "\n"); sys.stderr.flush()
def tok(*v):
    v = [str(x) if isinstance(x, int) and not isinstance(x, bool) and x >= 0 else "-" for x in v]
    return "" if all(x == "-" for x in v) else "/".join(v)
def short(s, n):
    s = " ".join(str(s).split())
    return s if len(s) <= n else s[:n] + "…"
result, err = None, True
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        ev = json.loads(line)
    except ValueError:
        say(line); continue
    if not isinstance(ev, dict):
        continue
    if ev.get("type") == "assistant":
        for b in (ev.get("message") or {}).get("content") or []:
            if not isinstance(b, dict):
                continue
            if b.get("type") == "text" and str(b.get("text", "")).strip():
                say(short(b["text"], 300))
            elif b.get("type") == "thinking" and str(b.get("thinking", "")).strip():
                say("思考：" + short(b["thinking"], 400))
            elif b.get("type") == "tool_use":
                i = b.get("input") or {}
                arg = i.get("command") or i.get("file_path") or i.get("pattern") or i.get("path") or ""
                desc = "（%s）" % short(i["description"], 80) if i.get("description") else ""
                say("→ %s%s %s" % (b.get("name"), desc, short(arg, 200)))
    elif ev.get("type") == "user":
        for b in (ev.get("message") or {}).get("content") or []:
            if isinstance(b, dict) and b.get("type") == "tool_result" and b.get("is_error"):
                c = b.get("content")
                if isinstance(c, list):
                    c = " ".join(x.get("text", "") for x in c if isinstance(x, dict))
                say("  ✗ " + short(c or "", 200))
    elif ev.get("type") == "result":
        result = ev.get("result") or ""
        err = bool(ev.get("is_error")) or ev.get("subtype") != "success"
        say("== 結束：%s，%s 回合，%d 秒" % (ev.get("subtype"), ev.get("num_turns"), (ev.get("duration_ms") or 0) // 1000))
        mu = ev.get("modelUsage") if isinstance(ev.get("modelUsage"), dict) else {}
        names = [k for k in mu if isinstance(k, str) and k.replace("-", "").replace(".", "").isalnum()]
        if names:   # CLI 別名（opus）換成實際的模型名稱；用了多個模型時取輸出最多的
            say("== 模型：" + max(names, key=lambda k: (mu[k] or {}).get("outputTokens") or 0 if isinstance(mu[k], dict) else 0))
        u = ev.get("usage") if isinstance(ev.get("usage"), dict) else {}
        t = tok(u.get("input_tokens"), u.get("cache_read_input_tokens"), u.get("cache_creation_input_tokens"), u.get("output_tokens"))
        if t:
            say("== 用量：tok=" + t)
if result is None:
    say("沒有收到 claude 的 result 事件"); sys.exit(1)
sys.stdout.write(result if result.endswith("\n") else result + "\n")
sys.exit(1 if err else 0)
'

# agy 的 stream-json（stdin）→ 進度摘要（stderr）＋最後的回覆（stdout）。
# 事件：init、step_update（tool 的 ACTIVE／DONE、agent_response 的 text_delta）、result（status、response、error）。
# agy 不輸出思考內容，進度只有工具呼叫與回覆文字。沒有 result 事件或 status 不是 SUCCESS 時結束碼 1；
# 不是 JSON 的行原樣轉到 stderr，不認得的事件縮短後轉到 stderr（以免漏掉警告）。
# result.usage 是整次執行各步驟的累計（2026-12-14 實測）：input_tokens 不含 cache_read_tokens，output_tokens 已含
# thinking_tokens（total_tokens = input + output），沒有快取寫入。用量印法同 _CLAUDE_STREAM_PY。
_AGY_STREAM_PY='
import json, re, sys
def say(s):
    sys.stderr.write(s + "\n"); sys.stderr.flush()
def tok(*v):
    v = [str(x) if isinstance(x, int) and not isinstance(x, bool) and x >= 0 else "-" for x in v]
    return "" if all(x == "-" for x in v) else "/".join(v)
def short(s, n):
    s = " ".join(str(s).split())
    return s if len(s) <= n else s[:n] + "…"
result, err, texts = None, True, {}
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        ev = json.loads(line)
    except ValueError:
        say(line); continue
    if not isinstance(ev, dict):
        continue
    kind = ev.get("event")
    if kind == "init":
        continue
    if kind == "step_update":
        st = ev.get("step_update") or {}
        state, typ = st.get("state"), st.get("step_type")
        if typ == "tool":
            info = st.get("tool_info") or {}
            name = st.get("tool_name") or info.get("name") or "?"
            if state == "ACTIVE":
                p = info.get("parameters") or {}
                arg = " ".join(str(v) for v in p.values() if isinstance(v, (str, int, float)))
                say("→ %s %s" % (name, short(arg, 200)))
            elif state == "DONE":
                m = re.search(r"Command exited with code (\d+)", str(info.get("output") or ""))
                if m and m.group(1) != "0":
                    say("  ✗ %s exit %s" % (name, m.group(1)))
            elif state:
                say("  ✗ %s %s %s" % (name, state, short(st.get("error") or info.get("output") or "", 200)))
        elif typ == "agent_response":
            i = st.get("step_index")
            texts[i] = texts.get(i, "") + str(st.get("text_delta") or "")
            if state != "ACTIVE":
                t = texts.pop(i, "")
                if t.strip():
                    say("進度：" + short(t, 300))
        continue
    if kind == "result":
        r = ev.get("result") or {}
        result = r.get("response") or ""
        err = r.get("status") != "SUCCESS"
        if r.get("error"):
            say("錯誤：" + short(r["error"], 300))
        say("== 結束：%s，%s 回合，%d 秒" % (r.get("status"), r.get("num_turns"), int(r.get("duration_seconds") or 0)))
        u = r.get("usage") if isinstance(r.get("usage"), dict) else {}
        t = tok(u.get("input_tokens"), u.get("cache_read_tokens"), None, u.get("output_tokens"))
        if t:
            say("== 用量：tok=" + t)
        continue
    say("事件：" + short(line, 300))
if result is None:
    say("沒有收到 agy 的 result 事件"); sys.exit(1)
if result:
    sys.stdout.write(result if result.endswith("\n") else result + "\n")
sys.exit(1 if err else 0)
'

# ro_usage <引擎> <log>：印出這次唯讀執行（bin/review、bin/logic）的用量，給 DONE 事件尾端用；取不到就什麼都不印。
#   tok=<輸入>/<快取讀取>/<快取寫入>/<輸出>：固定四欄，引擎沒給的欄位寫 -；「輸入」不含快取，「輸出」含推理／思考。
#   - claude、agy：取 stream 解析器在 log 印的最後一行「== 用量：tok=…」。
#   - codex：用 log 開頭的 session id 找 rollout 檔（${CODEX_HOME:-~/.codex}/sessions），取最後一筆 token_count 的累計；
#     它的 input_tokens 含 cached_input_tokens，這裡扣掉。找不到 rollout 時只剩 log 結尾「tokens used」的總數
#     （未快取輸入＋輸出，拆不開），寫成 tok=total:<總數>。
ro_usage() {
  local engine="$1" log="$2" id f n
  [ -f "$log" ] || return 0
  if [ "$engine" != codex ]; then
    sed -n 's|^== 用量：\(tok=[-0-9]*/[-0-9]*/[-0-9]*/[-0-9]*\)$|\1|p' "$log" | tail -1
    return 0
  fi
  id="$(sed -n 's/^session id: \([0-9A-Za-z-]\{1,\}\)$/\1/p' "$log" | head -1)"
  if [ -n "$id" ] && command -v python3 >/dev/null 2>&1; then
    f="$(find "${CODEX_HOME:-$HOME/.codex}/sessions" -type f -name "rollout-*-$id.jsonl" 2>/dev/null | head -1)"
    if [ -n "$f" ]; then
      n="$(python3 -I -c "$_CODEX_ROLLOUT_PY" "$f" 2>/dev/null || true)"
      if [ -n "$n" ]; then echo "tok=$n"; return 0; fi
    fi
  fi
  n="$(awk 'p { gsub(/[, \r]/, ""); if ($0 ~ /^[0-9]+$/) v = $0; p = 0; next } /^tokens used[ \r]*$/ { p = 1 } END { if (v != "") print v }' "$log")"
  if [ -n "$n" ]; then echo "tok=total:$n"; fi
}

# ro_model <引擎> <模型> <log>：這次唯讀執行實際用的模型，給 DONE 事件的 model= 用（bin/usage 拿它套單價）。
#   claude 取 _CLAUDE_STREAM_PY 印的最後一行「== 模型：…」，沒有就用 --model 給的值；codex、agy 就是給的值（agy 已不含 effort 後綴）。
ro_model() {
  local engine="$1" model="$2" log="$3" m=""
  if [ "$engine" = claude ] && [ -f "$log" ]; then
    m="$(sed -n 's/^== 模型：\([A-Za-z0-9._-]\{1,\}\)$/\1/p' "$log" | tail -1)"
  fi
  printf '%s\n' "${m:-$model}"
}

# codex rollout 檔（argv[1]）→ <輸入>/<快取讀取>/<快取寫入>/<輸出>；沒有可用的 token_count 就不印
_CODEX_ROLLOUT_PY='
import json, sys
u = None
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    try:
        ev = json.loads(line)
    except ValueError:
        continue
    p = ev.get("payload") if isinstance(ev, dict) else None
    if isinstance(p, dict) and p.get("type") == "token_count" and isinstance(p.get("info"), dict):
        t = p["info"].get("total_token_usage")
        if isinstance(t, dict):
            u = t
def num(k):
    v = (u or {}).get(k)
    return v if isinstance(v, int) and not isinstance(v, bool) and v >= 0 else None
inp, cached = num("input_tokens"), num("cached_input_tokens")
if inp is not None and cached is not None:
    inp = inp - cached if inp >= cached else None
v = ["-" if x is None else str(x) for x in (inp, cached, num("cache_write_input_tokens"), num("output_tokens"))]
if any(x != "-" for x in v):
    print("/".join(v))
'

# render <範本> <目的地> [KEY=VALUE ...]：替換 {{KEY}}，目的地已存在就拒絕（不覆蓋）
render() {
  local src="$1" dest="$2"; shift 2
  [ -f "$src" ] || die "找不到範本：$src"
  [ ! -e "$dest" ] || die "已存在，不覆蓋：$dest"
  local script="s|{{TEAM_ROOT}}|$TEAM_ROOT|g;s|{{TEAM_STATE}}|$TEAM_STATE|g;s|{{PROJ_ROOT}}|$PROJ_ROOT|g"
  local kv key val
  for kv in "$@"; do
    key="${kv%%=*}"
    val="${kv#*=}"
    script="$script;s|{{$key}}|$val|g"
  done
  mkdir -p "$(dirname "$dest")"
  sed "$script" "$src" > "$dest"
}

# ---- 任務書欄位、工作區指紋（bin/event、bin/review、bin/verify、bin/fingerprint 共用）----

task_file() { echo "$TEAM_STATE/tasks/$1-$2.md"; }   # <proj> <slug>

# 從任務書讀專案 cwd（「| 專案 cwd | `路徑` |」那一列）
task_cwd() {
  sed -n 's/^| 專案 cwd | `\([^`]*\)`.*/\1/p' "$1" | head -1
}

# 從任務書讀派工基準的 base commit（「- base commit：`sha`」）
task_base() {
  sed -n 's/^- base commit：`\([0-9a-f]\{7,40\}\)`.*/\1/p' "$1" | head -1
}

sha256() { if command -v shasum >/dev/null; then shasum -a 256; else sha256sum; fi | cut -c1-64; }

# 讀取專案 git 用的執行檔與路徑（只用在唯讀查詢）。
# WSL 裡看 Windows 磁碟（/mnt/<碟>/…）的專案時，WSL 的 git 對不上 Windows git 寫的 index 檔案資訊，
# 又因 --no-optional-locks 不能回寫，每次都重讀所有檔案（大專案一次十幾分鐘）；Windows 的 git.exe 只要幾秒。
# - 條件：有 wslpath、路徑在 /mnt/<碟>/、找得到 git.exe（PATH 或 WIN_GIT_BIN），且試跑 rev-parse 成功。
# - git.exe 收不到 WSL 的環境變數：GIT_CONFIG_COUNT／KEY_n／VALUE_n 改成 -c 參數帶過去，兩邊設定一致，算出的指紋相同。
# - 任一條件不成立（例如 agent 的沙箱擋掉 Windows 執行檔）就用 WSL 的 git，結果相同，只是慢。
# - WIN_GIT=0 可關閉。判斷結果依 cwd 快取。
# 用法：proj_git <cwd> <git 參數...>
_PG_CWD="" _PG_MODE="" _PG_PATH="" _PG_BIN=""
_proj_git_pick() {
  local cwd="$1" bin wp
  _PG_CWD="$cwd" _PG_MODE="wsl" _PG_PATH="$cwd" _PG_BIN=""
  [ "${WIN_GIT:-1}" != 0 ] || return 0
  case "$cwd" in /mnt/[a-z]/*) ;; *) return 0 ;; esac
  command -v wslpath >/dev/null 2>&1 || return 0
  bin="${WIN_GIT_BIN:-$(command -v git.exe 2>/dev/null || true)}"
  [ -n "$bin" ] && [ -x "$bin" ] || return 0
  wp="$(wslpath -w "$cwd" 2>/dev/null)" || return 0
  "$bin" -C "$wp" rev-parse HEAD >/dev/null 2>&1 </dev/null || return 0
  _PG_MODE="win" _PG_PATH="$wp" _PG_BIN="$bin"
}
proj_git() {
  local cwd="$1" i=0 k v
  shift
  [ "$_PG_CWD" = "$cwd" ] || _proj_git_pick "$cwd"
  if [ "$_PG_MODE" != win ]; then
    git -C "$cwd" "$@"
    return
  fi
  local cfg=()
  while [ "$i" -lt "${GIT_CONFIG_COUNT:-0}" ]; do
    eval "k=\${GIT_CONFIG_KEY_$i:-} v=\${GIT_CONFIG_VALUE_$i:-}"
    [ -z "$k" ] || cfg+=(-c "$k=$v")
    i=$((i + 1))
  done
  "$_PG_BIN" ${cfg[@]+"${cfg[@]}"} -C "$_PG_PATH" "$@"
}

# proj_git_slow <cwd>：WSL 裡專案在 Windows 磁碟（/mnt/<碟>/），git.exe 卻用不了（例如 agent 的沙箱擋掉）時回傳 0。
# 這時只能用 WSL 的 git 掃整個專案：大專案要好幾分鐘，還可能拖垮 /mnt/c（2026-12 兩次 /mnt/c 掛掉時都有沙箱內的 WSL git 在掃大專案）。
# WIN_GIT=0（明確選用 WSL 的 git）或不在 WSL（沒有 wslpath）時回傳 1。
proj_git_slow() {
  [ "${WIN_GIT:-1}" != 0 ] || return 1
  case "$1" in /mnt/[a-z]/*) ;; *) return 1 ;; esac
  command -v wslpath >/dev/null 2>&1 || return 1
  _proj_git_pick "$1"
  [ "$_PG_MODE" != win ]
}

# 工作區指紋：HEAD + 相對 base 的 diff（含二進位）+ 未追蹤檔案的路徑與內容 hash。
# 只讀不寫（--no-optional-locks、hash-object 不帶 -w），唯讀沙箱內也能算。
# git 經 proj_git 呼叫（Windows 磁碟上的專案改用 git.exe，指紋與 WSL git 相同）。
# 用法：work_fp <cwd> <base>  → 印出 12 碼 hex
work_fp() {
  local cwd="$1" base="$2"
  _proj_git_pick "$cwd"   # 先在本 shell 判斷，下面管線裡的子 shell 直接沿用，不必每次重試
  {
    proj_git "$cwd" rev-parse HEAD | tr -d '\r'
    proj_git "$cwd" --no-optional-locks diff --binary "$base"
    proj_git "$cwd" --no-optional-locks ls-files -o --exclude-standard -z |
      while IFS= read -r -d '' f; do
        # symlink 記指向（hash-object 處理不了指向資料夾的 symlink）
        if [ -L "$cwd/$f" ]; then
          printf '%s link:%s\n' "$f" "$(readlink "$cwd/$f")"
        else
          # </dev/null：WSL 叫 git.exe 會讀走 stdin，把 while 剩下的檔名吃掉，只剩第一個未追蹤檔算進指紋
          printf '%s %s\n' "$f" "$(proj_git "$cwd" hash-object -- "$f" </dev/null | tr -d '\r')"
        fi
      done
  } | sha256 | cut -c1-12
}

# review_result <報告>：bin/review 寫進事件的結果。報告最後一個非空行必須是完整的
# 「RESULT: PASS|FAIL <N> Blocker <M> Major <K> Minor」，且 PASS ⇔ Blocker＋Major 為 0（roles/review-rd.md 的結論規則）；
# 合格印「PASS 0 Blocker …」，否則印「UNKNOWN <原因>，請 lead 人工判讀」（AGENT.md §2.6：UNKNOWN 不可當 PASS）。
review_result() {
  local last re='^RESULT: (PASS|FAIL) ([0-9]+) Blocker ([0-9]+) Major ([0-9]+) Minor$'
  # 先拿掉 \r 再找非空行：CRLF 報告結尾的空行只剩 "\r"，gawk 會把它算成非空行
  last="$(tr -d '\r' < "$1" | awk 'NF { l = $0 } END { print l }' | sed 's/[[:space:]]*$//')"
  if ! [[ "$last" =~ $re ]]; then
    echo "UNKNOWN 報告最後一行不是完整的 RESULT 行，請 lead 人工判讀"
    return 0
  fi
  local verdict="${BASH_REMATCH[1]}" b=$((10#${BASH_REMATCH[2]})) m=$((10#${BASH_REMATCH[3]}))
  if [ "$verdict" = PASS ] && [ $((b + m)) -gt 0 ]; then
    echo "UNKNOWN PASS 卻有 ${b} Blocker ${m} Major，請 lead 人工判讀"
  elif [ "$verdict" = FAIL ] && [ $((b + m)) -eq 0 ]; then
    echo "UNKNOWN FAIL 卻沒有 Blocker／Major，請 lead 人工判讀"
  else
    echo "${last#RESULT: }"
  fi
}

# 某任務最後一筆符合工作線規則的「<TYPE> <role> <proj> <slug>」事件行（沒有就印空字串）：
# - 未設 TEAM_WS：只比對裸 <role>（不匹配其他工作線的 <role>@ws）
# - 設了 TEAM_WS：比對 <role>@<TEAM_WS> 與裸 <role>（agent 忘了加 @ws 時的退路，絕不匹配 <role>@其他ws）
last_event_line() {   # <TYPE> <role> <proj> <slug>
  [ -f "$EVENTS" ] || return 0
  awk -v t="$1" -v r="$2" -v p="$3" -v s="$4" -v ws="$TEAM_WS" '
    $1 ~ /^[0-9-]+$/ && $2 ~ /^[0-9:]+$/ && $3 == t && $5 == p && $6 == s &&
    ($4 == r || (ws != "" && $4 == r "@" ws)) { line = $0 }
    END { if (line != "") print line }
  ' "$EVENTS"
}

# bin/verify、bin/review、bin/logic 代寫的事件，lead 從腳本結束就會知道結果；
# 把 watch 的讀取位置推到這一行之後，免得下次開 bin/watch 又回報一次。
# watch.offset 到這一行之間若有本工作線可能要回報的 DONE／BLOCKED（例如 watch 沒在跑時 agent 交件），就不推：寧可重複也不漏。
# 篩選比 bin/watch 的 mine 寬（不含 @ 的事件一律算），所以不會誤判成「沒有要回報的」。
watch_offset_skip() {   # <EVENTS.log 行號>
  local f="$LOGS/watch.offset" n="$1" off
  off="$(cat "$f" 2>/dev/null || true)"
  case "$off" in ''|*[!0-9]*) return 0 ;; esac   # 還沒有 offset：watch 第一次會從結尾開始
  case "$n" in ''|*[!0-9]*) return 0 ;; esac
  [ "$n" -gt "$off" ] || return 0
  if [ "$n" -gt "$((off + 1))" ] &&
     sed -n "$((off + 1)),$((n - 1))p" "$EVENTS" | awk -v ws="$TEAM_WS" '
       $3 == "DONE" || $3 == "BLOCKED" {
         a = $4
         if (a !~ /@/) { found = 1 }
         else if (ws != "" && length(a) > length(ws) + 1 && substr(a, length(a) - length(ws)) == "@" ws) { found = 1 }
       }
       END { exit !found }'; then
    return 0
  fi
  printf '%s\n' "$n" > "$f"
}

# 某任務最後一筆「<TYPE> <role> <proj> <slug>」事件裡的 fp=（沒有就印空字串）
last_event_fp() {   # <TYPE> <role> <proj> <slug>
  last_event_line "$@" | sed -n 's/.* fp=\([0-9a-f]\{12\}\).*/\1/p'
}

# 同上，取驗收清單 hash cl=（12 碼或 none；沒有就印空字串）
last_event_cl() {   # <TYPE> <role> <proj> <slug>
  last_event_line "$@" | sed -n 's/.* cl=\([0-9a-f]\{12\}\).*/\1/p; s/.* cl=none\( .*\)\{0,1\}$/none/p'
}

# 驗收清單 hash：任務書「### 驗收清單」到下一個標題（#～###）之間的表格列。
# 去掉「結果」欄（依表頭找欄位；lead 在 fingerprint 之後的驗收步驟才填，算進來會一填就不符），
# 其餘欄（#、驗收項目與預期結果、誰驗、證據）每格去掉前後空白、連續空白壓成一個；分隔列（|---|）不算。
# 儲存格裡跳脫的 \| 不當欄位分隔。找不到清單或清單沒有任何列時印 none。
# 用法：checklist_fp <任務書>  → 12 碼 hex 或 none
checklist_fp() {
  local rows
  rows="$(tr -d '\r' < "$1" | awk '
    /^###[ \t]+驗收清單[ \t]*$/ { inlist = 1; next }
    inlist && /^(#|##|###)[ \t]/ { exit }
    inlist && /^[ \t]*\|/ {
      line = $0
      gsub(/\\\|/, "\001", line)
      sub(/^[ \t]*\|/, "", line); sub(/\|[ \t]*$/, "", line)
      n = split(line, c, "|")
      sep = 1
      for (i = 1; i <= n; i++) {
        gsub(/^[ \t]+|[ \t]+$/, "", c[i]); gsub(/[ \t]+/, " ", c[i])
        if (c[i] !~ /^:?-+:?$/) sep = 0
      }
      if (sep) next
      if (!header) {
        header = 1
        for (i = 1; i <= n; i++) if (c[i] ~ /^結果/) skip = i
      }
      out = ""
      for (i = 1; i <= n; i++) if (i != skip) out = out "|" c[i]
      gsub(/\001/, "\\|", out)
      print out
    }')"
  if [ -z "$rows" ]; then echo none; return; fi
  printf '%s\n' "$rows" | sha256 | cut -c1-12
}
