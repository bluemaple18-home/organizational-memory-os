# 重播與證據邊界

在 `<repo-root>/product/personal-memory`：

```sh
PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby test/g6_skill_registration.rb
PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby test/g6_review_entry.rb
PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby test/conformance_3c.rb
```

兩支獨立測試都在 mktemp HOME 執行；3c 已包含它們，不是額外手動才會跑的 gate。
其餘三支為 `conformance_3a.rb`、`conformance_3b.rb`、`conformance_upstream.rb`。

## 已執行但未通過的真 Host 完整測試

`fixture-probe.rb` 建合成安裝與一筆 Candidate，從產品目錄以 `bundle exec ruby -Ilib`
執行；輸出 fixture 路徑。`full-cycle-probe.rb <fixture>` 開真 Host 同行程五回合，
只保存 text／tool event／result 與 SQLite 觀測，不匯出原始思考。
腳本有 API 費用上限、360 秒停止條件；只在允許使用既有登入與合成 HOME 時執行。

**此份 full-cycle-probe.rb 是失敗版本的重現附件，不是已通過的驗收程式。**
最後 Bash allow 用 current 路徑，產品 hook 提供的是 versions 路徑，造成自動拒絕。
下一次重播之前先修 exact executable preflight，不能盲目再跑或擴成全 Bash allow。
本輪 native discovery、主動邀請與問答是有效觀測；最終保存未通過。

`native-discovery.json` 來自原生 init skills 清單，只保留本題兩個布林值。
`full-observable.jsonl` 僅合成訊息及可見工具往返；`full-states.jsonl` 是獨立只讀 SQLite
觀測；`protocol-keys.jsonl` 僅 MCP metadata 鍵名；`ids.jsonl` 僅測試 session IDs。
路徑已換為 `<fixture>`／`<repo-root>`，不能把去路徑化文字直接當執行路徑。

真 Host 成功路徑與自動化 conformance 是兩個判定，不相互代替。
