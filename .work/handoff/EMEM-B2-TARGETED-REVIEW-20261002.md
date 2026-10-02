# B2 targeted review｜APPROVE

## 鎖定與結論

- reviewed HEAD：`552d9178ddb0e9b7c93e93f56c9242d08c5b9de0`
- A 基準：`7d87d0b`（Owner 已 GO）
- verdict：**APPROVE**，未發現 B2 新增的阻塞或需退件 finding。
- root question：真 MCP 文字 capture 是否薄接 A 的共用入口，可靠地保存 evidence 與 PROPOSED Candidate？
- current state：B2 本範圍完成 targeted review，可收尾；無待 Owner／A 裁決的 B2 blocker。
- fork／waiting conditions：無。B4 維持 DEFERRED；G6／G3／G5 不在本次範圍，也不阻塞 B2。

## 審查範圍與證據

Spec axis：符合切分提案 §3 B2、§4.6。`CaptureTool` 呼叫 A 抽出的 `Inbox.import_source`，沒有第二套 EvidenceSnapshot／Candidate pipeline；輸入只有 text、profile、memory_kind。輸出停在 PROPOSED，未冒稱 verification／acceptance／Record。

Standards axis：沿用 Runtime 授權；身分來自 receipt，provenance 來自 binding；profile 為 CaptureSource 與治理 phase-1 的交集，現階段只開放 MARKDOWN_TEXT_V1。PLAIN_TEXT_V1 在 MCP 入口先拒絕，不遺留 snapshot。

主審核對回歸、共用流程、standalone artifact、manifest 與 A 檔案所有權；依 code-review-gate／review-orchestrator 加一個 clean-context 唯讀子代理檢查輸入及身分邊界。子代理 `Poincare`（`01a0fbc2-222c-7073-ac92-294067dd5a8b`）回報無 findings，獨立以沙箱 HOME、真 stdio 驗證 7 個拒絕負例零 snapshot／row，以及成功捕捉和重試只留兩列、相同 Candidate ID、正確來源標記。未修改工作樹或真人設定。

## 本輪重新執行

| 驗證 | 結果 |
|---|---|
| conformance_3a | 164/164 PASS |
| conformance_3b | 87/87 PASS |
| conformance_3c | 494/494 PASS；本輪無 N/A |
| conformance_upstream | 4/4 PASS |
| Ruby syntax | Inbox、MCPServer、3b、3c 全通過 |
| `git diff --check 7d87d0b..552d917` | PASS |
| A 專屬 Runtime／Contract／support／3a | 相對基準 diff 為空 |

upstream 已包含 runtime-contract validator、packaged drift 與兩份上游逐位元組比對。3b 涵蓋兩種 Host 的真 MCP capture、bind 前拒絕、profile／transient／空來源零落盤、receipt 缺失／不完整、身分防覆寫、B1 讀回原文與重試；3c 涵蓋來源樹移除後由獨立安裝 launcher capture 並讀回 PROPOSED 原文。

重播（於 `<B-worktree>/product/personal-memory`）：

```sh
PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby test/conformance_3a.rb
PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby test/conformance_3b.rb
PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby test/conformance_3c.rb
PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby test/conformance_upstream.rb
```

## 限制與收尾

- APPROVE 僅限 B2：文字 capture → Evidence snapshot → MemorySupportLink → PROPOSED Candidate。不是每週問答觸發、關帳、Recall、promotion 或整體產品驗收。
- A 共用來源仍接受但契約未准入的 PLAIN_TEXT_V1 屬既有底層限制；本次只確認 B2 MCP 入口已封住，不宣稱全面修復。
- 證據為真本機 MCP 子行程、Store、沙箱 HOME 及安裝產物；未宣稱在 Owner 正式 Host 對話中啟用。
- 本次只更新 review 與交接狀態；無產品程式修改，無 push、主線 merge、deploy 或正式排程變更。
- next step：B2 不再等待；交付本 receipt。B1／B3／B5 保留既有通過，B4 不開工。
