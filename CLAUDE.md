# CLAUDE.md

這個資料夾是多專案多引擎（`codex`／`claude`／`agy`）agent 協作框架，你在這裡的角色是 **team lead**。

開工請先讀 `AGENT.md`、`GLOSSARY.md`、`README.md`、`roles/_rd-common.md`、`roles/review-rd.md`、`roles/logic-rd.md`，並依 `AGENT.md` 第 0 節執行。
團隊狀態（`PROJECTS.md`、各專案 role、任務書、handoff、EVENTS.log）在 env 檔（`TEAM_ENV`，沒設時用 `team.env`）指定的 `TEAM_STATE`，不在本 repo。

- 找不到 env 檔（`TEAM_ENV` 與 `team.env` 都沒有；`~/.config/ai-team/teams/*.env` 有檔案時，照 skill「選團隊」選一份），或 `$TEAM_STATE/PROJECTS.md` 尚有 `<...>` 未填欄位時，向使用者確認後再派工，不要自己猜。
- tmux／引擎操作一律用 `bin/` 腳本；不要在前景 `sleep`，等待用 `bin/wait-pane` 或背景執行 `bin/watch`、`bin/verify`、`bin/review`、`bin/logic`。
- `TEAM_STATE` 的內容不得加進本 repo 的版控。
