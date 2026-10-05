# G6-a A 方案交付：受限支援與明確恢復指引

狀態：READY_FOR_TARGETED_REVIEW；不是 `-c` 根治，不是 G6／產品完整 GO。

## 決策與版本

- Owner 要求「評估然後開工」，明示 A/B 方向由 B 線裁量。本次選 A，不重跑已定案機制觀測。
- baseline：`c1e32e3`；branch：`codex/emem-g6a-resume-guidance`；沿用 app-managed 的 `emem-ab-integration` worktree。
- 工作期間觀察 main 已到 `0968ea7`（含 `19c5100` 文件提交）；本分支未 rebase/merge，沒有納入或改動 A 的 contract.rb。未提交的 main 使用者內容不動。
- 依 root-cause-triage 及 TDD：既有兩輪 Host 證據為機制基準，新增真 stdio 的拒絕／恢復回歸；不建立第二套 authority 或 session registry。
- B 方向不採：官方 [CLAUDE_ENV_FILE](https://code.claude.com/docs/en/hooks#persist-environment-variables) 保證的是後續 Bash；Owner 的兩輪證據顯示 MCP 先啟動，不能假定已啟動 MCP 會取得 hook 後寫入的 env。

## 使用者可見變更

1. Claude Code 的 `MCP_NO_SESSION_RECORD` 保持原錯誤碼與拒絕，補「若用 -c／--continue，請結束對話並在原專案目錄用明確 claude --resume」指引。不把 hook 缺失一律診斷為 -c。
2. SessionStart 每次提供由**自己的原生 payload session_id** 組成的接續指令，不依賴待回顧數量；以 Shellwords 安全編碼，MCP 不猜原 ID、不採模型輸入。
3. 指令只給使用者執行；hook／skill 明說不得自行開另一個 Claude、不得改走 CLI 繞過拒絕，重開後仍須 MCP 成功。
4. INSTALL 同步支援邊界、恢復步驟與非 -c／hook 缺失的處理；不是叫使用者重裝。

產品變更只有 `lib/omos/mcp_server.rb`、`lib/omos/entry/session_start.rb`、`skills/weekly-review/SKILL.md`、`INSTALL.md`；測試只改既有 `test/g6_review_entry.rb`。

## 驗證證據

### RED → GREEN

- 新測試在未改產品時：2 tests / 7 assertions / 2 failures / 0 errors。
- 精確失敗為：原 MCP detail 沒有 resume 指引；原 hook 沒有帶原 ID 的接續指令。非載入或環境錯誤。
- 修補後：`g6_review_entry.rb` 6 tests / 78 assertions / 0 failures / 0 errors / 0 skips。
- 已安裝 artifact 的 hook 也驗到可用的原 ID 指令；既有 CLI 路徑與引號測試保留。
- 測試範圍：同 cwd 留有另一個合法 session，新 MCP ID 對 read/write/capture/closeout 均 REFUSED；零 memory row、零 closeout、零 snapshot；模型自填 session_id 無法恢復；MCP 回覆不洩漏或猜用另一筆 session ID；以原 ID 啟動才讀取成功。
- Codex missing record、Claude 缺 native ID 不收到 Claude continue 診斷。source startup／resume、沒有 review receipt 的 hook 均提供自己原 ID 的指令；Codex hook 不提供 Claude 指令。
- 此測試已由既有 3c 閘門自動執行，不另設需人記得跑的門。

### 全套回歸

- 3a：164/164 PASS。
- 3b：87/87 PASS。
- 3c：508/508 PASS（包含 G6 entry 6 tests / 78 assertions）。
- upstream：4/4 PASS。
- runtime contract validator、weekly review cycle validator：PASS。
- packaged governance drift：9 files byte-identical PASS。
- 3 個 Ruby 變更檔 syntax、git diff --check：PASS。
- 相對 c1e32e3，Runtime／Contract／support／inbox／規格完全未動。
- 本機原始完整測試 log：`/private/tmp/emem-g6a-validation-AEtUAU/`。

## 重播

在本分支的 product/personal-memory，用 Ruby 3.4 的 bundle exec 執行：

```sh
bundle exec ruby test/g6_review_entry.rb
bundle exec ruby test/conformance_3a.rb
bundle exec ruby test/conformance_3b.rb
bundle exec ruby test/conformance_3c.rb
bundle exec ruby test/conformance_upstream.rb
```

本輪 full conformance 各自使用合成 HOME；沒有重裝正式環境、沒有呼叫 Claude 模型、沒有新增真人問答證據。機制證據引用 main 的 `.work/evidence/g6a/round1.log`／`round2.log`。

## 限制與下一步

- **`-c` 仍不能綁定。** 本次完成的是 Owner 授權 A 方案的受限支援 UX，不能寫成透明修復、完整 G6 GO 或無限制可發送。
- 本輪未測模型看到新版提示後是否正確轉述；不以文件靜態存在冒充模型遵從性。
- 本輪未 merge/push、未改正式設定、未清理殘留空 DB、未重打對外 ZIP。B4、D1～D3 維持 DEFERRED，visibility 詞彙等 Owner 裁決。
- 下一步交 CC targeted review；批准後另行整合 main 現有 `0968ea7` 與打包，交付須保留 `-c` 不支援的揭露。
