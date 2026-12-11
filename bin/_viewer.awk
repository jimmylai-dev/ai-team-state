# bin/_viewer.awk — 進度窗格（viewer_open）的過濾；log 檔本身不過濾
#
# - claude：只顯示 _CLAUDE_STREAM_PY 印的「思考：」行。
# - codex：只顯示 codex exec 輸出裡 codex／thinking 段落的內容（codex 沒有另外的思考摘要，codex 段就是它邊做邊說明的文字，
#   最後一段是報告本身）；exec、user 等段落與檔頭不顯示。
# - agy（傳入 -v engine=agy）：agy 1.5.18 不輸出內部思考，改顯示工具動作（→）、工具失敗（✗）、進度文字（進度：）與錯誤。
# - 各引擎的結束行（「== 結束」）一律顯示，才看得出已經跑完。
{
  l = $0
  gsub(/\033\[[0-9;]*m/, "", l)
  if (l ~ /^思考：/ || l ~ /^== 結束/) { print l; fflush(); sec = ""; next }
  if (engine == "agy") {
    if (l ~ /^→ / || l ~ /^  ✗ / || l ~ /^進度：/ || l ~ /^錯誤：/) { print l; fflush() }
    next
  }
  if (l ~ /^(codex|thinking|exec|user|tokens used)$/) { sec = l; next }
  if (sec == "codex" || sec == "thinking") { print l; fflush() }
}
