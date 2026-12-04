# PROJECTS.md — 本專案組的設定

> 本檔位於 `TEAM_STATE`（不進框架 repo 的版控），由 `bin/init-state` 從範本建立。
> 路徑、session、預設模型等環境值寫在本團隊的 env 檔（`TEAM_ENV`，沒設時用框架目錄的 `team.env`），本檔不重複。
> 尚未填寫的欄位保留 `<...>`，派工前由 lead 向使用者確認後補上，**不要自己猜**。

## 環境

執行環境：`<macOS／Linux／Windows（WSL）>`。tmux（3.2 以上）與要用到的引擎 CLI（`codex`／`claude`／`agy`；`bin/review` 與 `bin/logic` 用 `claude`／`agy` 時另需 `bwrap` 與 `pasta`）裝在執行 `bin/` 腳本的那一邊；Windows 的 lead 用 `bin/wsl` 呼叫腳本（AGENT.md §0「Windows（WSL）」）。

## 專案與 agent 對照

| agent | 專案 | 目錄名（`$PROJ_ROOT` 下） | 建構 | 一句話定位 |
|-------|------|--------------------------|------|-----------|
| `<proj>-rd` | `<專案名>` | `<專案目錄名>` | `<Maven / npm / Gradle / ...>` | `<這個專案是做什麼的>` |
| `review-rd` | （唯讀全專案） | — | — | 由 `bin/review` 以唯讀沙箱執行，每次審查一個新實例 |
| `logic-rd` | （唯讀全專案） | — | — | lead 需要查邏輯時用 `bin/logic` 派工（不在固定流程內） |

新增專案：在表內加一列，並執行 `bin/new-role <proj> <目錄名>` 後填寫該 role。

## 專案專屬限制

只寫「會讓 agent 做錯」的限制。沒有就刪掉該節。

### 編譯與測試

| 專案 | 編譯指令 | 測試指令 | 備註 |
|------|---------|---------|------|
| `<proj>` | `<例：mvn -o clean package>` | `<例：mvn test>` | `<agent 能不能自己編譯？>` |

### 資料庫與外部系統（如有）

- `<誰可以直連資料庫、連的是測試還是正式環境>`
- `<lead 有沒有可用的唯讀查詢工具>`

### 規範庫（如有）

架構規範集中在：`<路徑>`。派工時要把對應檔案路徑寫進任務書。規範庫不在專案目錄裡時，把它加進 env 檔的 `AGENT_READ_DIRS`，claude agent 才能不經核准讀到。

### 已知會出現的核准

agent 停在核准畫面時的處理（補充 AGENT.md §3.2 的通用規則）：

| 畫面上的指令 | 處理 | 原因 |
|---|---|---|
| `<指令>` | 選 1 / 拒絕 | `<原因>` |
