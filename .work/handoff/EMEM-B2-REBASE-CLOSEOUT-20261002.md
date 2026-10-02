# B2 capture rebase 收尾

## 鎖定

```text
base       35439e1   A 線 G1 interview accountability review 基準
branch     codex/emem-b-read-surface
worktree   /Users/matt/Documents/ChatGPT/知識庫-emem-b
status     READY_FOR_TARGETED_REVIEW
```

## 本輪處理

- 將 B 線 rebase 到 `35439e1`。
- A 已依 HARD STOP 撤除失真的 R5 identity 比對斷言；保留「不得把 Runtime
  回來的 rows 再過濾一次」。B2 `CaptureTool` 的合法身分傳遞不再被誤殺。
- G1 更新的 closeout fixture 與 3c `build_done(..., interview:)` 已納入；B2
  capture／read 整合回歸維持全綠。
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

`test/support.rb` 與 `test/conformance_3a.rb` 均與 A 線 `35439e1`
逐位元組一致，已包含：

- `MCPClient` 的 `home:` 必填
- `seed_install_receipt`
- `Fixtures::TENANT`
- `PresenceStub`
- `PresenceDouble#enabled?`

checkpoint-1 對基準完成；B2 未另改 `support.rb`。

## 驗證

```text
3a  137/137 PASS｜總檢查 137
3b   87/87  PASS｜總檢查 87
3c  494/494 PASS｜總檢查 494
Ruby syntax：inbox.rb、mcp_server.rb、conformance_3b.rb、conformance_3c.rb 全通過
git diff --check：通過
```

## 交付邊界

B2 只交付：真 MCP 文字 capture → Evidence snapshot → MemorySupportLink
→ PROPOSED Candidate，並驗證授權先於落盤、receipt identity 與 Host binding
不可由模型覆寫、重試不重複建列。不代表 Record materialization、
verification、acceptance、Recall 或 B4 已完成。
