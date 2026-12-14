# README — ai-team-state

繁體中文 | [English](./README.en.md)

多專案多引擎 agent 協作框架：一個 team lead 帶多個開發 agent（支援 `codex`、`claude`、`agy`）＋ 唯讀審查與邏輯查核 agent（`bin/review`、`bin/logic` 以唯讀方式執行，引擎一樣可選 `codex`、`claude`、`agy`），分工開發各自負責的專案。
lead 不寫專案的程式，只派工與彙整。協作模型用語見 [GLOSSARY.md](./GLOSSARY.md)。

## 開發流程

lead 依涉及的專案派工；每個開發 agent 只修改自己負責的專案。以下是單一專案從派工到結案的流程，細則見 [AGENT.md](./AGENT.md)。

```mermaid
flowchart TD
    task["lead 建任務書、派工"] --> dev["開發 agent 開發<br/>交 handoff 與 DONE"]
    dev --> verify{"bin/verify<br/>重跑編譯與測試"}
    verify -->|PASS| review{"bin/review<br/>唯讀審查"}
    verify -->|FAIL| dev
    review -->|需修正| dev
    review -->|PASS| accept{"fingerprint 一致<br/>lead 逐項驗收"}
    accept -->|未達標| dev
    accept -->|通過| close["結案、回報"]
```

<details>
<summary>完整流程圖（含各種退回與分支）</summary>

```mermaid
flowchart TD
    issue["使用者提出需求"] --> task["lead 準備分支、任務書與驗收清單"]
    task --> spawn["bin/spawn-agent 派工"]
    spawn --> dev["開發 agent 回報 START，開發與自查"]
    dev --> done["更新 handoff，再回報 DONE<br/>記錄 fp，凍結工作區"]
    done --> inspect["lead 讀 handoff、抽驗 diff"]
    inspect --> verify{"bin/verify<br/>重跑編譯與測試"}
    inspect -->|無法自動驗證的專案| review
    verify -->|PASS| review{"bin/review<br/>獨立唯讀審查"}
    verify -->|程式錯誤，退回原 agent| dev
    verify -->|環境或腳本錯誤| repair["lead 修正驗證環境或腳本"]
    repair --> verify
    review -->|FAIL：實作問題，退回原 agent| dev
    review -->|FAIL：邏輯、規則或任務書問題| decide["lead 判斷，必要時問使用者<br/>任務書有錯先更正"]
    decide -->|退回修正| dev
    review -->|PASS 但有該修的 Minor| dev
    review -->|PASS| fp{"bin/fingerprint<br/>版本是否一致？"}
    fp -->|否| drift["lead 查明變動，要求重新交件"]
    drift --> done
    fp -->|是| accept{"lead 逐項驗收"}
    accept -->|未達標，退回原 agent| dev
    accept -->|只剩使用者確認項目| user{"待使用者驗收"}
    user -->|通過| accept
    user -->|未通過，退回原 agent| dev
    accept -->|全部通過| close["整理教訓、回報結果<br/>結案，任務書移到 tasks/done/"]
```

</details>

- `bin/watch` 在派工後監看事件與 agent 狀態；遇到 `BLOCKED` 由 lead 協調，規則不明時再請使用者決定。
- `bin/logic` 是選用的唯讀邏輯查核，可在派工前或開發後協助 lead 查證問題。
- `review` 結果為 `UNKNOWN` 時，由 lead 人工判讀，不直接當作通過。
- 已在 `PROJECTS.md` 註明無法自動驗證的專案，略過 `verify` 進入審查，回報時須明列未驗證項目。
- review 意見分流見 [AGENT.md](./AGENT.md) §1：非邏輯問題（含會誤導後人的 Minor）直接退回；邏輯、業務規則或任務書問題先由 lead 判斷。

## 框架與資料分開

| 位置 | 內容 | 版控 |
|------|------|------|
| `TEAM_ROOT`（本 repo） | 流程文件、用語表、參考文件（`docs/`）、共用與唯讀 role、通用安全設定（`bootstrap/`）、範本、`bin/` 腳本 | ✅ |
| `TEAM_STATE`（自訂路徑） | 你的專案組資料：PROJECTS、各專案 role、任務書、handoff、EVENTS.log | ❌ |

`TEAM_STATE` 在 `team.env` 裡設定，可以放在任何地方：git repo 之外，或團隊自己的私有 repo（要版控與備份時用；該 repo 的 `.gitignore` 必須忽略 `EVENTS.log` 與 `.logs/`）。不要放進公開的 repo。
同一份框架可以帶多個 team：每個 team 一份 env 檔，用 `TEAM_ENV=<路徑> bin/...` 切換。

## 誰該讀什麼

| 角色 | 入口 |
|------|------|
| team lead | [AGENT.md](./AGENT.md)（流程）、[GLOSSARY.md](./GLOSSARY.md)（用語）、`$TEAM_STATE/PROJECTS.md`（專案組設定）、`$TEAM_STATE/LEAD.md`（團隊補充規則，有的話） |
| `<proj>-rd`（開發 agent） | [roles/_rd-common.md](./roles/_rd-common.md)（共用規範）＋ `$TEAM_STATE/roles/<proj>-rd.md`（專案專屬，由 `bin/spawn-agent` 一起帶入） |
| `review-rd` | [roles/review-rd.md](./roles/review-rd.md)（由 `bin/review` 帶入） |
| `logic-rd` | [roles/logic-rd.md](./roles/logic-rd.md)（由 `bin/logic` 帶入，查邏輯用） |

## 如何開始

```bash
cp team.env.example team.env        # 填 TEAM_STATE、PROJ_ROOT、TMUX_SESSION、TMUX_SOCKET、DEFAULT_MODEL
bin/init-state                      # 建立 TEAM_STATE 與 PROJECTS.md
# 填寫 $TEAM_STATE/PROJECTS.md
bin/new-role <proj> <專案目錄名>     # 每個專案一次，填寫其「專案硬規範」
# 若要使用 agy 引擎，首次註冊全域安全 hook（不影響你自己的 agy）：
bash bootstrap/install-agy-hook.sh
```

審查與邏輯查核要用 `claude` 或 `agy` 時，另外安裝 `bubblewrap` 與 `passt`（Linux／WSL）：它們在唯讀沙箱裡執行。沒裝（含 macOS）時 `agy` 會拒絕執行，`claude` 退回不能跑 git 的模式。保證範圍與限制見 [AGENT.md](./AGENT.md) §2.1。

Windows：tmux 與引擎 CLI 裝在 WSL，上面的指令在 WSL 裡跑；之後 lead 從 Git Bash 用 `bin/wsl <腳本> …` 呼叫（AGENT.md §0「Windows（WSL）」）。

之後依 AGENT.md §0 開工。

專案 role 若仍重複 `roles/_rd-common.md` 的通用規範，清理方式見 [docs/upgrade-rd-common.md](./docs/upgrade-rd-common.md)。

## 用 skill 啟動（任何目錄都可）

`skills/ai-team/SKILL.md` 是 Claude Code 的手動 skill。連到個人 skill 目錄後，在任何目錄開 Claude Code 都能用：

```bash
ln -s "$PWD/skills/ai-team" ~/.claude/skills/ai-team    # 你的 ~/.claude/skills 若是連到別處，就連進那個目錄
```

```
/ai-team                         # 回報現況
/ai-team 加專案 <目錄、建構方式、定位…>
/ai-team <需求>                   # 派工
```

看 agent 畫面：`tmux -L <TMUX_SOCKET> attach -t <TMUX_SESSION>`（使用工作線 `TEAM_WS=<ws>` 時 session 為 `<TMUX_SESSION>-<ws>`；未設 `TMUX_SOCKET` 則省去 `-L`）。

## 腳本

以下腳本在需要並行多任務時皆支援前綴 `TEAM_WS=<ws>` 切換工作線（細節見 [AGENT.md](./AGENT.md) §0「工作線」）：

| 腳本 | 用途 |
|------|------|
| `bin/init-state` | 建立／檢查 TEAM_STATE（在 git repo 內且未被忽略會報錯；路徑經過 symlink 會警告，`bin/spawn-agent` 也會） |
| `TEAM_WS=<ws> bin/spawn-lead <claude\|claude-<帳號>\|codex\|agy> <issue>` | 在使用者自己的 tmux（目前 lead 所在的 session，或 `LEAD_SESSION`）開 window `lead-<ws>`，啟動新 lead 接手這條工作線（AGENT.md §0「開新 lead window」） |
| `.githooks/pre-push` | 防外洩：push 前掃新增內容、commit 訊息與作者，含 `.local/leak-patterns` 的字就擋下；啟用見下方「公開 repo 的防外洩檢查」 |
| `bin/lint` | 檢查 `bin/` 與 `tests/` 腳本的語法，以及 bash 3.2 會誤判的「變數後緊接非 ASCII 字元」（要寫成 `${var}`）；改過 `bin/` 或 `tests/` 後跑一次 |
| `bin/new-role <proj> <dir>` | 從範本建立專案 role 與驗證腳本範本 |
| `bin/new-task <proj> <dir> <slug>` | 建立任務書並記錄派工基準（分支、base commit、既有改動）；設 `TEAM_WS` 時自動填入 `<proj>-rd@<ws>` |
| `bin/spawn-agent <proj> <dir> <engine> <model> <effort> <slug>` | 在 `agents` window（一角色一 pane，支援 `codex`／`claude`／`claude-<帳號>`／`agy`）開／重開開發 agent，帶入 `_rd-common.md`、專案 role 與任務書，含專案鎖（最多等 90 秒並以結束碼 0/3/4/5/6 回報狀態） |
| `bin/send <agent> <msg>` | 送訊息並確認送出（依引擎判別工作中與核准字樣；支援 `@role` pane 與舊式 window；核准／信任／退出時拒送並印畫面；補 Enter 前確認輸入框內容） |
| `bin/peek <agent> [n]` | 看畫面並附引擎與前景程式標題列（支援 `@role` pane 與舊式 window） |
| `bin/wait-pane <agent> <regex> [秒]` | 等畫面出現字樣 |
| `bin/watch [秒]` | 背景監看：DONE/BLOCKED（依 `TEAM_WS` 分線，附期間 START）、各引擎核准畫面（`APPROVAL <agent>（<engine>）`）、信任提示、引擎退出、連續閒置（`WATCH_IDLE`，預設 600 秒）、逾時（附引擎與工作中／閒置）；支援 `WATCH_IGNORE` |
| `bin/verify <proj> <slug>` | lead 在交件工作區的乾淨複本重跑編譯與測試（`verify/<proj>.sh`），寫報告並代寫事件（有 `TEAM_WS` 寫 `verify@<ws>`、log 進 `.logs/ws/<ws>/`） |
| `bin/verify <proj> --approve` | 讀過驗證腳本後登記其 hash；腳本被改過就拒跑 |
| `bin/review <proj> <dir> <slug> <model> <effort> [輪]` | 唯讀審查（`REVIEW_ENGINE=codex`／`claude`／`claude-<帳號>`／`agy`，預設 `codex`），寫報告並代寫事件（有 `TEAM_WS` 寫 `review-rd@<ws>`、log 進 `.logs/ws/<ws>/`） |
| `bin/logic <proj\|-> <slug> <model> <effort> [輪] [dir...]` | 唯讀邏輯查核（`LOGIC_ENGINE=codex`／`claude`／`claude-<帳號>`／`agy`，預設 `codex`），寫報告並代寫事件（有 `TEAM_WS` 寫 `logic-rd@<ws>`）；不要求工作區指紋 |
| `bin/fingerprint <proj> <slug>` | 比對目前工作區與 DONE／verify／review 的指紋，以及任務書目前的驗收清單 hash 與 review 記下的 `cl=`（不含「結果」欄；依 `TEAM_WS` 分線）；結案前必跑 |
| `bin/usage <proj> <slug> [--write]` | 印出任務各角色、各輪的 token 用量（Markdown 表）：開發 agent 從 codex／claude／agy 的 session 檔找派工 prompt 指到本任務書的 session，依每次 DONE 分輪；review-rd、logic-rd 加總事件的 `tok=`；未計入 lead。「API 參考」欄照 `bin/_usage.py` 的 `PRICES`（官方 API 標準定價）換算成美元，只供比較，不是實際帳單；沒有單價的模型寫 `-`；表下另列合計金額由輸入、快取讀取、快取寫入、輸出各佔多少。`--write` 寫進任務書「## 用量」（重跑整節覆寫）。只做統計，不擋流程 |
| `bin/event <TYPE> …` | 寫 EVENTS.log（agent 與腳本共用；`<proj>-rd` 與 `<proj>-rd@<ws>` 的 DONE 皆自動計算 `fp=`） |
| `bin/wsl <腳本> [參數…]` | Windows（Git Bash）的 lead 經 WSL 呼叫上面任一腳本，參數原樣傳遞；`TEAM_ENV` 可寫 Windows 路徑，`TEAM_WS` 等變數經 `WSLENV` 帶進去（AGENT.md §0「Windows（WSL）」） |
| `bootstrap/install-agy-hook.sh` | 冪等註冊 `bootstrap/agy-gate.py` 為全域 agy PreToolUse hook（key `"ai-team-state-gate"`，只在 `TEAM_AGY_POLICY=rd` 時介入） |

## 公開 repo 的防外洩檢查

本 repo 是公開的，不能出現公司名稱、內部系統、專案代號、本機路徑或私人 email。每台要 push 的電腦都要啟用一次：

```bash
git config core.hooksPath .githooks
cp bootstrap/leak-patterns.example .local/leak-patterns   # 一行一個 grep -E 規則，大小寫不分
```

- `.local/leak-patterns` 不進版控。沒有這個檔或裡面沒有規則時，所有 push 都會被擋下。
- 只掃新增的行、commit 訊息與作者，刪除外洩內容的 commit 不會被擋。
- 確認是誤判才用 `LEAK_CHECK_SKIP=1 git push` 略過。
- 從其他框架副本搬改進進來時，重新寫過再 commit，不要直接複製貼上。

## 檔案流向（都在 `$TEAM_STATE`）

```
tasks/<proj>-<slug>.md          ← lead 寫，agent 讀；結案移到 tasks/done/
tasks/logic-<slug>.md           ← lead 寫，logic-rd 讀（邏輯查核問題書，選用）
handoff/<proj>-rd-<slug>.md     ← <proj>-rd 寫，review-rd + lead 讀
handoff/verify-<proj>-<slug>.md ← bin/verify 寫（lead 重跑的編譯與測試），review-rd + lead + <proj>-rd 讀
handoff/review-<proj>-<slug>.md ← bin/review 寫（review-rd 的輸出），lead + <proj>-rd 讀
handoff/logic-<slug>.md         ← bin/logic 寫（logic-rd 的輸出），lead 讀
verify/<proj>.sh                ← lead 寫，bin/verify 執行（hash 登記在 $TEAM_ROOT/.local/，不進版控）
LESSONS.md                      ← lead 寫：每個任務的教訓與去向
EVENTS.log                      ← bin/event append，所有工作線共用，bin/watch 分線監看
.logs/                          ← 未設 TEAM_WS 時的啟動 prompt、verify／review／logic 輸出、watch.offset
.logs/ws/<ws>/                  ← 工作線 <ws> 專屬的啟動 prompt、verify／review／logic 輸出、watch.offset
```

同一個任務從頭到尾用**同一個 `<slug>`**（不含專案前綴）。被退回修正時**更新原 handoff**，不要新增檔案。

## EVENTS.log 格式

一行一事件，append only，一律用 `bin/event` 寫：

```
<日期> <時間> <TYPE> <agent> <proj> <slug> <檔案|-> <摘要>
```

使用工作線（`TEAM_WS=<ws>`）時，`<agent>` 欄填 `<角色>@<ws>`（如 `api-rd@login-timeout`、`verify@login-timeout`、`review-rd@login-timeout`、`logic-rd@login-timeout`）；未設 `TEAM_WS` 時填裸 `<角色>`。

```
2026-01-01 13:50:10 DONE logic-rd api login-timeout handoff/logic-login-timeout.md 問題 1 成立，找到 1 個邊界反例 model=gpt-6.3-astra tok=41230/388096/-/5120
2026-01-01 14:02:11 START api-rd@login-timeout api login-timeout - 已讀任務書，開始
2026-01-01 14:32:05 DONE api-rd@login-timeout api login-timeout handoff/api-rd-login-timeout.md 新增逾時設定，已編譯與測試通過 fp=3f2a9c01be47
2026-01-01 14:40:12 DONE verify@login-timeout api login-timeout handoff/verify-api-login-timeout.md PASS exit=0 fp=3f2a9c01be47
2026-01-01 15:10:41 DONE review-rd@login-timeout api login-timeout handoff/review-api-login-timeout.md FAIL 1 Blocker 0 Major 2 Minor fp=3f2a9c01be47 cl=9d0e4b7a21c3 model=claude-opus-5-5 tok=12/402811/35210/9874
2026-01-01 15:48:02 BLOCKED web-rd web login-page handoff/web-rd-login-page.md 等 api 的 response 欄位定義
```

事件類型：`START`（已讀任務書）/ `DONE`（完成；verify、review 的摘要以 `PASS`／`FAIL` 開頭，review 報告最後一行格式不符或結論與數量矛盾時為 `UNKNOWN`，需 lead 人工判讀）/ `BLOCKED`（卡住，需 lead 決定）。

`fp=<12 碼>` 是工作區指紋：`<proj>-rd`（含 `<proj>-rd@<ws>`）的 DONE 由 `bin/event` 自動加上，verify／review 記下自己跑的是哪個版本（`logic-rd` 不綁工作區指紋）。三者相同才代表驗證與審查的就是最後交件的程式碼（`bin/fingerprint` 比對）。

`cl=<12 碼>` 是驗收清單 hash：`bin/review` 記下審查當時任務書「驗收清單」的 hash（`#`、驗收項目、誰驗、證據 4 欄，不含「結果」欄；沒有清單時為 `none`）。review 之後改了清單，`bin/fingerprint` 會印 `MISMATCH`，要重新 review。

`tok=<輸入>/<快取讀取>/<快取寫入>/<輸出>` 是這次唯讀執行用掉的 token：`bin/review`、`bin/logic` 跑完時從引擎的輸出取得，接在 DONE 事件最尾端，前面另記這次實際用的模型 `model=<模型>`（claude 取 result 的 `modelUsage` 裡的實際名稱，不是 `opus` 這類別名），只做事後統計，不影響流程；取不到用量就兩個都不帶。固定四欄，引擎沒給的欄位寫 `-`；「輸入」不含快取，「輸出」含推理／思考，四欄都是整次執行各回合的累計。各引擎的來源：

- `claude`：stream-json 的 `result.usage`（`input_tokens`、`cache_read_input_tokens`、`cache_creation_input_tokens`、`output_tokens`）。
- `agy`：stream-json 的 `result.usage`（`input_tokens`、`cache_read_tokens`、`output_tokens`；沒有快取寫入，`thinking_tokens` 已含在 `output_tokens`）。
- `codex`：用 log 開頭的 `session id` 找 `~/.codex/sessions`（或 `$CODEX_HOME/sessions`）裡的 rollout 檔，取最後一筆 `token_count` 的累計，輸入扣掉 `cached_input_tokens`。找不到 rollout 時只有 log 結尾 `tokens used` 的總數（未快取輸入＋輸出，拆不開），寫成 `tok=total:<總數>`。

## 目錄

```
ai-team-state/                 # TEAM_ROOT（版控）
├── AGENT.md  GLOSSARY.md  README.md  README.en.md  GIT-COMMIT.md  CLAUDE.md
├── team.env.example           # team.env 不進版控
├── bin/                       # 腳本（bash 3.2 相容）
├── bootstrap/                 # 通用安全邊界：claude-rd.settings.json、agy-gate.py、install-agy-hook.sh；防外洩規則範本 leak-patterns.example
├── docs/                      # 細則：agent-startup.md、manual-approval.md、restart-mid-task.md、rewrite-commits.md、upgrade-rd-common.md、user-acceptance.md
├── roles/                     # _rd-common.md、review-rd.md、logic-rd.md
├── skills/                    # Claude Code lead 用 skill
├── .githooks/                 # pre-push 防外洩檢查（見「公開 repo 的防外洩檢查」）
├── .local/                    # 不進版控、agent 寫不到：bin/verify 登記的腳本 hash、選填 claude-rd.settings.json（額外 deny）、leak-patterns
├── tests/                     # 腳本測試，用假引擎：bash tests/ro-sandbox.sh（唯讀沙箱、review 的 RESULT 解析、用量 tok=）、bash tests/checklist-fp.sh（驗收清單 hash）、bash tests/usage.sh（bin/usage）
└── templates/                 # PROJECTS.md、LESSONS.md、role-rd.md、task.md、logic-task.md、handoff-rd.md、handoff-review.md、verify.sh

$TEAM_STATE/                   # 你的資料（不進本 repo 的版控）
├── PROJECTS.md
├── LESSONS.md
├── EVENTS.log
├── roles/<proj>-rd.md
├── verify/<proj>.sh
├── tasks/  tasks/done/
├── handoff/
└── .logs/                     # 未設工作線用根目錄；工作線在 .logs/ws/<ws>/
```
