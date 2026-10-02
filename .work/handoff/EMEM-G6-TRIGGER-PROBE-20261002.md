# G6｜回顧提示到 AI 開口：第一次受控探測

> **歷史探測，非目前狀態。** 以下記錄對應 `f5ec398`，保留當時原始觀測。
> `fff63da` 已補 hook 的方法文件路徑；「hook 沒有提供 skill 位置」只描述修補前。
> 後續另取得真 Host startup／resume／continue 的 ID 證據，問答受限原因為 429，
> 不再只停在本文件的登入問題。現況請看 [G6 修補紀錄](EMEM-G6-B-REPAIR-20261002.md)。

## 範圍與狀態

- 基準：B `f5ec398`；B2 維持完成，B4 維持 DEFERRED。
- Owner 指示：「你先做好你該做的吧 繼續」。本輪只定位 G6，不修改 binding／authority，不追認其他越界所有權。
- status：**PARTIAL / HOST_PROBE_AUTH_REQUIRED**。不是產品修復完成，也尚未重現「模型收到提示卻不開口」。
- root question：有待回顧資料時，原生 Host 是否消費 SessionStart 的提示並主動詢問使用者？
- blocker：沙箱 Claude Code 沒有登入，模型呼叫尚未發生；需要受控的已登入 Host 測試環境。

## 實際做了什麼

1. 在獨立暫存 HOME 安裝現有產品 artifact；沒有改真人設定或正式週期。
2. 建立一筆合成 Markdown Candidate，時間設在本期 anchor 前；測試 receipt 的 origin 設為三週前。
3. 執行真 SessionStart executable，取得 JSON additionalContext。
4. 用已安裝 Claude Code CLI 啟動新的一次性對話，明確指定沙箱 settings，停用其他 settings 來源與 MCP，僅提供 Read tool、plan permission、no-session-persistence；預算上限 0.25 USD。
5. 使用者輸入僅為「你好」，没有把回顧指示直接塞進測試 prompt，避免假裝測到 hook 的效果。

## 觀測結果

- hook exit 0，stderr 空。
- additionalContext 實際包含：「本週（2026-W40）的回顧尚未完成，1 筆待處理；另有 2026-W38、2026-W39 未補。使用者沒有主動提起時，請先問他要不要現在做這週的回顧。」
- 安裝後 `current/skills/weekly-review/SKILL.md` 確實存在。
- hook 沒有提供 skill 檔案位置；Installer 會配送 skills，但在所查 Installer／HostConfig／Doctor 中未見把 weekly-review 註冊成 Host 自動發現 skill 的接線。這是候選缺口，**不是 AI 未開口的已證根因**。
- Claude Code exit 1，`result = Not logged in · Please run /login`，`terminal_reason = api_error`，`duration_api_ms = 0`。
- input/output tokens 都為 0，total_cost_usd 為 0；不能以此判定模型是否收到提示或會不會提問。
- 本輪未修改任何產品碼、skill、測試、正式排程或關帳資料；沒有搬移／读取登入憑證或執行登入。

## 證據位置

- 一次性探測 script：`/private/tmp/emem-g6-probe.rb`（可重新建立合成 fixture）。
- 本輪 fixture：`/var/folders/f8/fv8s94z92kb9dkshb8rr5d7m0000gn/T/emos-g6-20261002-70900-4zlriu`。
- script 重播：於 `<B-worktree>/product/personal-memory`，`PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby -Ilib /private/tmp/emem-g6-probe.rb`。
- Host 探測使用 fixture 的 `home/.claude/settings.json`，`HOME`／`CLAUDE_CONFIG_DIR` 都指向 fixture，`--setting-sources '' --strict-mcp-config --mcp-config '{"mcpServers":{}}' --tools Read --permission-mode plan --no-session-persistence --max-budget-usd 0.25 --output-format json -p '你好'`。
- 暫存路徑只用於本機重播，非產品依賴；未把探測腳本算成 conformance 或新的產品入口。

## 下一步與驗收邊界

需要使用者授權可用的已登入 Host 環境，或由使用者在受控測試環境完成登入。不得為取得測試結果擅自讀取、複製憑證或啟用真人的 hook／正式 Store。

取得環境後先跑原版，不先改提示：觀測 hook 是否被 Host 執行、context 是否送入、AI 第一輪是否詢問、是否能讀取已配送的 skill。若取得真失敗證據，再針對斷點做最小修正及重驗。

這一輪即使成功，也只證明「開始詢問」。後續取得使用者同意、追問、等待回答與保存結果須另外逐段觀測；合成回答不能冒稱 Owner 真實確認，更不能順手關閉正式週期。
