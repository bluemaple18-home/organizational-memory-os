# B2 capture rebase 收尾

## 鎖定

```text
base       7d87d0b   A 線 G1 L4 repair-02 基準
branch     codex/emem-b-read-surface
worktree   /Users/matt/Documents/ChatGPT/知識庫-emem-b
status     APPROVE（2026-10-02 targeted review，reviewed HEAD 552d917）
```

## 本輪處理

最新複核與收尾以 `EMEM-B2-TARGETED-REVIEW-20261002.md` 為準；下列重播數字保留為 rebase 當時紀錄，最新一輪 3c 為 494/494、無 N/A。

- 將 B 線 rebase 到 `7d87d0b`。
- A 已依 HARD STOP 撤除失真的 R5 identity 比對斷言；保留「不得把 Runtime
  回來的 rows 再過濾一次」。B2 `CaptureTool` 的合法身分傳遞不再被誤殺。
- G1 L4 repair-01 的 `CLOSEOUT_REJECTED`、`rejected_path`、最小 rejection
  envelope 與 oracle 反向約束已納入；B2 capture／read 整合回歸維持全綠。
- A 已補齊 runtime-contract validator 的 `ERROR_CONTRACT`、`rejected_path`
  binding 與必要鍵；B 線新增執行 `conformance_upstream.rb`，兩個上游 gate
  與兩份逐位元組比對皆通過。
- `inbox.rb` 衝突保留 A 的正式 `import_source` 與
  `authorize_capture!(surface:, binding:)`，移除 B 早期「A seam 尚未交付」的
  暫時 fallback。
- 保留 B1/B2 的真 MCP stdio 驗收、manifest 與 standalone artifact
  驗收。
- 第一次 3c 重跑抓到 rebase 遺失「B1 無 source checkout 回傳完整
  resource」斷言；manifest 依約轉紅（493/494）。補回原斷言後
  494/494。
- B4 維持 DEFERRED；本輪沒有配送 historical comparison derivation、
  沒有新增 Contract seam。

## checkpoint-1 重對基準

`test/support.rb` 與 `test/conformance_3a.rb` 均與 A 線 `7d87d0b`
逐位元組一致，已包含：

- `MCPClient` 的 `home:` 必填
- `seed_install_receipt`
- `Fixtures::TENANT`
- `PresenceStub`
- `PresenceDouble#enabled?`

checkpoint-1 對基準完成；B2 未另改 `support.rb`。

## 驗證

```text
3a  164/164 PASS｜總檢查 164
3b   87/87  PASS｜總檢查 87
3c  491/491 PASS｜總檢查 494（3 項本環境 N/A）
upstream 4/4 PASS｜總檢查 4
runtime contract validator：PASS（codes=51）
packaged governance drift：PASS（9 files byte-identical）
Ruby syntax：inbox.rb、mcp_server.rb、conformance_3b.rb、conformance_3c.rb 全通過
git diff --check：通過
```

## 交付邊界

B2 只交付：真 MCP 文字 capture → Evidence snapshot → MemorySupportLink
→ PROPOSED Candidate，並驗證授權先於落盤、receipt identity 與 Host binding
不可由模型覆寫、重試不重複建列。不代表 Record materialization、
verification、acceptance、Recall 或 B4 已完成。
