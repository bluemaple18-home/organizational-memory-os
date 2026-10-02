# B2 capture rebase 收尾

## 鎖定

```text
base       71d0ad7   A 線 repair-02 新基準（R5 反向 AST 斷言）
branch     codex/emem-b-read-surface
worktree   /Users/matt/Documents/ChatGPT/知識庫-emem-b
status     BLOCKED_BY_A_R5_ASSERTION
```

## 本輪處理

- 將 B 線 rebase 到 `71d0ad7`。
- repair-02 的 R5 反向 AST 斷言會把 B2 `CaptureTool` 的合法身分傳遞連同
  同一個 method 內的 guard／錯誤處理一起判成違規；3a 因此為 118/119。
  B2 執行期回歸仍綠，但在 A 修正或裁決前不能標為可交付。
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

`test/support.rb` 與 `test/conformance_3a.rb` 均與 A 線 `71d0ad7`
逐位元組一致，已包含：

- `MCPClient` 的 `home:` 必填
- `seed_install_receipt`
- `Fixtures::TENANT`
- `PresenceStub`
- `PresenceDouble#enabled?`

checkpoint-1 對基準完成；B2 未另改 `support.rb`。

## 驗證

```text
3a  118/119 FAIL｜總檢查 119（R5 誤殺合法 B2 CaptureTool）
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
