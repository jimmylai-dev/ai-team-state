# 清理專案 role 裡與 `_rd-common.md` 重複的規範

`bin/spawn-agent` 會讓開發 agent 同時讀 `$TEAM_ROOT/roles/_rd-common.md` 與 `$TEAM_STATE/roles/<proj>-rd.md`。專案 role 若還保留通用規範，不改也能運作，但會重複而多耗上下文。對照 [templates/role-rd.md](../templates/role-rd.md) 清理：

1. 在開頭加上引用 `$TEAM_ROOT/roles/_rd-common.md` 與本檔 `<角色>`／`<proj>` 的提示。
2. 保留專案專屬段落（你是誰、開工前必讀、專案硬規範、不准做、驗證、專案特有的交件附加項）。
3. 刪除與 `_rd-common.md` 重複的通用段落（語言、邊界、程式碼維護責任、交件與指紋凍結、收到審查意見）。
