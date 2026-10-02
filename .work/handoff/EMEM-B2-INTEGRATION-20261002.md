# B2 接點整合與 MCP capture

> 歷史整合紀錄：下列阻塞已由 A 修正及後續 rebase 解除。B2 於 `552d917` 通過 targeted review；目前狀態與證據以 `EMEM-B2-TARGETED-REVIEW-20261002.md` 為準，不再等待 A 測試所有權裁決。

## 狀態／邊界

- root question：將 A 的 capture 前授權及共用 source 接到 B2，不重建 authority 或 pipeline。
- status：BLOCKED_ON_A_TEST_OWNERSHIP；真 MCP 與獨立安裝回歸通過，但 3a 跨線原始碼斷言衝突未解，不得標示 APPROVE 或 B2 完成。
- Owner 本輪要求：「先整合好吧」。僅本機 B 分支，不推送、不合併主線、不啟用真人 HOME。
- traces_to：切分提案 §6.4 B2「Evidence 可追溯（建立 Evidence snapshot 與 PROPOSED Candidate 的產品入口）」。
- 依據：A `9ab4d28` 接點與 `4c3c2e9` profile replay 修正；B 已通過基準 `50f5923`。
- 整合提交：`902a9ac` merge A 接點，`bfd9b50` cherry-pick profile 修正；未帶入 A 的 E 在場確認功能及其後續 doctor 改動。
- 整合後檢查發現 Inbox 另一處格式衝突標記尚未清乾淨，已修正；最終檔案須以本交接所在提交為準，不以中間提交作交付。
- CodeGraph 先前對 B worktree 回報未索引，本輪沿用 rg 與來源核對，不以 Git SHA 代替 source query。

## 實作

- Inbox 保留 B3 的契約單一來源，移除舊授權替身接法，改用 A 的 `import_source` 與真 `authorize_capture!(surface:, binding:)`。
- `personal_memory_capture(text:, profile:, memory_kind:)` 薄接 `CaptureSource::Build.from_text` → `Inbox.import_source`。
- owner／tenant 從 receipt 取得，provenance 從 server binding 取得；不提供相關 tool 參數，也不自行比較 tuple 或做 ACL。
- profile 為 A 共用來源支援集合與既有治理 phase-1 集合的交集，目前只有 `MARKDOWN_TEXT_V1`。`PLAIN_TEXT_V1` 仍未准入，不先存 snapshot 再等 evaluator 拒絕。
- 傳回既有 Inbox 結果與重試識別碼；Candidate 維持 PROPOSED、verification NOT_RUN、acceptance PENDING，不產生 Record。
- 未直接改 A 的 runtime、contract、support、規格或 3a；A 專屬檔案變動僅來自指定接點及修正提交。
- tool-design 技能用於收斂輸入邊界及回傳語意；evidence-first-acceptance 用於區分接線通過與整體驗收。

## 阻塞：A 的 M8／R5 斷言與 capture 接法互斥

`test/conformance_3a.rb` 的「R5 mcp_server.rb 不得自己比對 tuple」不是檢查 tuple 比較，而是禁止整份原始碼出現 `/employee_owner_ref|tenant_id/`。

A 的接線文件 §3 卻要求 MCP 從 receipt 取出這兩欄，傳入 `Inbox.import_source(owner_ref:, tenant_id:)`。本次 B2 正是照此做，沒有加 projection，但觸發原始碼斷言。

- 3a 實跑 72/73；唯一 FAIL 即此斷言。
- 不以字串拼接、反射或改名規避守衛。
- 已向 Owner 詢問是否授權定點修改 A 專屬 3a；未授權前不改。
- 建議保留所有 tool schema 無身分欄位檢查；projection 守衛須區分 ReadTool 讀取過濾與 CaptureTool 傳入可信 receipt 的必要接線。仍應保留 Runtime 行為負例，不只靠詞彙掃描。

## 驗證

於 `<B-worktree>/product/personal-memory` 使用：

```sh
PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby test/conformance_3a.rb
PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby test/conformance_3b.rb
PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby test/conformance_3c.rb
```

- 3a：72/73，唯一 FAIL 為上列原始碼斷言，未繞過或移除。
- 3b：87/87 PASS；manifest 更新後正常模式重跑 exit 0。
- 3c：492/492 PASS，無 N/A；新增 standalone capture 案例登錄 manifest 後，正常模式重跑 exit 0。
- Ruby syntax：Inbox／MCPServer／3b／3c 全通過。
- `git diff --check` 通過；lib 與 test 無剩餘 conflict marker。
- packaged governance drift：9 files byte-identical。

3b 覆蓋：Claude Code 與 Codex 真 stdio capture、空來源／不准入 profile／transient kind 零落盤、Codex bind 前零落盤、receipt 身分與 binding provenance 不受額外 arguments 覆寫、B1 讀回原文、同內容重試僅兩個 row／一份 snapshot，以及 server 重啟後缺失／不完整 receipt 不新增資料。

覆蓋對帳：3a 54 → A 改動後 73；3b 66 → 87（新增 21）。原「接縫不存在」library 負例改為真授權拒絕未知 surface；另兩條拒絕不再用假 Runtime，正例 wrapper 只觀測並呼叫真授權。工具清單具名更新為四個 tool（Codex 另加 bind），未刪除測試。

## 剩餘範圍

- B1／B3／B5 保留既有 APPROVE，但本次整合仍須回歸及獨立 review。
- B2 不宣稱完成；先解跨線 gate，再交獨立複核。
- B4 仍等待 A 的 comparison 接點與 prior Record 裁決，本輪沒做。
- B2 不等於自動捕捉、Recall 或 promotion 閉環；未在使用者正式 Host 對話中啟用。
- 回退依正常 revert 保存歷史；不 reset 或刪使用者工作。
