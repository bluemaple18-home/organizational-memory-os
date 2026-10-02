# G6-a 重現步驟

```
cd <proj>                     # 內含 .claude/settings.json ＋ .mcp.json ＋ hook.sh ＋ mcp.sh
claude -p  "..." --dangerously-skip-permissions < /dev/null   # A：startup
claude -c -p "..." --dangerously-skip-permissions < /dev/null   # B：resume（同一 session）
cat evidence/ids.log evidence/mcp.env.log
```

兩個 wrapper 都印同一個 `RUN_ID`，並帶 UTC 時間，所以 A 與 B 屬於同一次測試
是可驗證的（見 `resume-run-ids.log` 與 `resume-run-mcp-env.log`）。

`hook.sh` 把 `HOME` 導到沙箱後 exec 產品 hook；`mcp.sh` 繼承 env、只覆寫
`HOME` 後 exec 產品 MCP server。**`mcp.sh` 必須繼承 env** ——
`.mcp.json` 用明確 env block 會讓 Host 不注入 `CLAUDE_CODE_SESSION_ID`，
那會造出一個假的 `MCP_NO_SESSION_RECORD`（我第一版就踩了這個）。
