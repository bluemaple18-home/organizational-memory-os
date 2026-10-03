# G6-a 重現步驟

## RUN_ID 必須由外部產生

```sh
RUN="$(uuidgen)"          # **每次驗收重新產生**，不得寫死在 wrapper 裡
cd <proj>                 # .claude/settings.json ＋ .mcp.json ＋ hook.sh ＋ mcp.sh
G6_RUN_ID="$RUN" claude -p  "..." --dangerously-skip-permissions < /dev/null   # A：startup
G6_RUN_ID="$RUN" claude -c -p "..." --dangerously-skip-permissions < /dev/null   # B：resume
cat evidence/ids.log evidence/mcp.env.log
```

兩個 wrapper **都從環境讀 `G6_RUN_ID`、都記 UTC**。

> **前一版的做法是錯的**（2026-10-02 review P1）：`RUN_ID` 當時被我在寫
> wrapper 時就代換成一個固定字串，所以每次重跑都是同一個值，**不能證明兩筆
> log 屬於同一次測試**；而且 hook 那端沒有記 UTC。現在改成外部產生 ＋ 兩端
> 都記 UTC，交錯的時間戳才是關聯證據。

## 已知未解釋的現象

第一次嘗試 step 5 時曾出現一次 `MCP_NO_SESSION_RECORD`，我當時歸因為
「`.mcp.json` 有明確 `env` block 會讓 Host 不注入 `CLAUDE_CODE_SESSION_ID`」。

**那個歸因被實測反證**：reviewer 用與交付證據**逐位元組相同**、明確含 `env`
block 的 `.mcp.json` 重跑，Host 仍正常注入。

**所以那次失敗的真正原因目前未解釋。** 不要把它當成已知坑寫進文件。
