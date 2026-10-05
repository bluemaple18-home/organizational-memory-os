# G6 真機測試腳架修補（2026-10-05）

狀態：腳架接線 RED→GREEN；後續真人同-session 問答與存入已有證據（見末節）。G6-a 未解除，不代表全產品 GO。

## 目標與邊界

- Owner 回報互動測試 `MCP_MISSING_TRUSTED_AUTHORITY_ENV`、CLI due=0、history 無 origin；退出測試後由 Codex 修腳架。
- 只修改既有臨時 fixture 的 `proj/mcp.sh`、`proj/hook.sh`；不改 c1e32e3 產品、不重裝、不 merge/push、不改正式 Host 設定。
- root-cause-triage / TDD 先重現再修；預檢只模擬 Host 傳送 payload／讀取 Bash 環境檔，不宣稱已重跑真 Host 多輪問答。

## 證據與根因

- 2026-10-05 00:30（台北）的原始 ids.log：hook、MCP 都是 `ca836649-9154-4f8f-8f0a-22dce08b9e4d`，非 continue ID 分歧。
- 安裝產物的 `.claude.json` 原有 OMOS_HOST、OMOS_RUNTIME_SCOPE_MODE、OMOS_PERSONAL_MEMORY_STORE；project `.mcp.json` 改走 wrapper，wrapper 漏傳前述設定。原始 wrapper 的 stdio read 可重現 REFUSED。
- 原 hook 只在自身子程序指定 HOME，沒有把沙箱 HOME 交給 Host 後續 Bash；預檢觀察後續 Bash HOME=/Users/matt，於啟動產品 CLI 前阻止執行。
- 正式 `/Users/matt/.omos/personal-memory/personal.db` 存在，mtime 為 2026-10-05 00:32:20，大小 45056 bytes；與使用者測試相符。先前「正式環境零接觸」聲明撤回。未刪除、未更改該檔，亦未判定其內容可丟棄。

## 修補

1. MCP wrapper 補回安裝設定中的 Host/scope/store，保留 Host 原生 session env，不在 `.mcp.json` 放可能影響原生注入的 env block。
2. hook 經 Host 原生 `CLAUDE_ENV_FILE` 匯出測試 HOME/store/state，供後續 Bash 使用，不改 parent Claude 登入環境；缺接點時 hook 直接失敗、不輸出回顧提示。
3. 舊腳本已留存，回退僅需恢復這兩支 wrapper；回退會恢復已知缺陷，不可作為驗收環境。

## 可重播驗證

原 fixture 根目錄：`/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/g6i`。

在該目錄執行：

```sh
/opt/homebrew/opt/ruby@3.4/bin/ruby evidence/preflight-20261005.rb mcp
/opt/homebrew/opt/ruby@3.4/bin/ruby evidence/preflight-20261005.rb cli
```

- RED：mcp 確實為 `MCP_MISSING_TRUSTED_AUTHORITY_ENV`；cli 確實為 Bash HOME 未隔離，預檢阻止 CLI。
- GREEN：真正 installed artifact stdio MCP read 回 WAL；CLI review due 含 WAL、history 有 origin 且成功。
- 每輪比對正式 DB 與 sidecar 的檔案集合、size、mtime、SHA256，均不變。
- 缺 CLAUDE_ENV_FILE 負例：hook 非零退出；兩 wrapper `sh -n`、預檢 `ruby -c` 通過。
- integration worktree 仍 c1e32e3、乾淨，git diff --check 通過；無產品變更，未以舊 conformance 當成本次實跑。

可保存的腳本副本：`.work/evidence/g6-fixture-20261005/`。副本中的預檢依賴上列原 fixture；不可直接在副本目錄執行冒充完整 fixture。

## 剩餘驗收

- 必須用新的互動 session 重新驗證 Host 消費環境檔、模型取內容→具體提問→停等→最後確認→history 與 SQLite closeout 一致。
- 本輪未消耗模型呼叫、未代替 Owner 回答、未關帳，未宣告 step 5／6 通過。
- 只路由產品的 HOME 與 store，不是 OS 層沙箱；Claude 自身登入／session 記錄仍可能使用真實家目錄，不得宣稱任意工具全面隔離或正式家目錄完全零接觸。
- 使用者先前看到的 W40 由 fixture／產品週期邏輯輸出；不是本報告自行認定目前台北日曆週。

## 後續真人同-session 結果（2026-10-05 00:54 後核對）

狀態：本次測試資料的「讀內容→提問→等待→Owner 最終確認→持久化」路徑通過；不含 continue/resume、正式安裝完整驗收、Recall、promotion、B4。

證據：Owner 在本對話提供逐步截圖，Codex 以 `sqlite3 -readonly` 直接讀取原 fixture 的 `closeouts` 與 `operation_journal`，未呼叫產品寫入工具。

- 原生 hook / MCP ID 都為 `fd0219d3-35c0-4b45-b311-a95b54081f2b`；同一 startup session。
- step 5：畫面顯示讀回 WAL 決策，針對公司跟進與 W39 跳過提問；Owner 回答並明確要求先不要存，AI 只整理、停等。
- step 6：Owner 明確發出「確認，請保存這次實際問答、完成 W40 回顧，並跳過 W39」後，SQLite 實際出現兩筆 terminal closeout。
- W40：`NO_PROMOTION`，`is_terminal=1`，台北 00:53:49；interview 保存兩題與答案「不用標成需要公司知道」「W39 可以跳過」。Candidate category `UNSEEN` 的 decided_by=AI，與分類由 AI 提出的畫面一致，不把同意存檔冒充 USER 分類。
- W39：`SKIPPED`，`is_terminal=1`，台北 00:54:09；interview 已保存相同問答。
- journal 僅兩筆 `CLOSEOUT_COMMIT`：op_seq=20 / 22，與上述時刻、週期一致。中間 op_seq=21（00:53:54）是 W39 缺 interview 被 `PMR_CLOSEOUT_INTERVIEW_REQUIRED` 拒絕；補問答後才成功。這是一次重試，不是零錯誤路徑。
- 沒有更早的 CLOSEOUT_COMMIT，與 00:50 截圖中的等待相符；本次不主張已建立不可偽造的人類確認憑證。
- 正式家目錄 DB 的 size/mtime 仍為前次觀測值；此次嘗試 readonly SQL 查正式 DB 因 `unable to open database file (14)` 未成功，未放寬權限、未重試寫入，不把它算成正式 DB 內容驗證。這不影響已成功讀取的沙箱 closeout 證據。

剩餘：W39 第一次漏 interview 是觀測到的操作瑕疵；本輪已被守衛拒絕並成功補足。先前的正式目錄殘留檔未清理。G6-a 及全產品未完成項維持原狀，禁止擴大本次通過範圍。
