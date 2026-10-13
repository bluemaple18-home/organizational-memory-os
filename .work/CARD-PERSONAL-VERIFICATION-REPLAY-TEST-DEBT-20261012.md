---
id: PERSONAL-VERIFICATION-REPLAY-TEST-DEBT-20261012
status: CLOSED
type: test-debt
lane: single（實作可用 Sonnet，Mainline＋GPT review）
model: Sonnet
traces: S3 review（reviewer 2026-10-12：「拿掉既有 receipt replay」存活變異，值得獨立開卡）
---

# 查核憑證「重放既有那張」沒有承重的測試

## 事實

`runtime/verification_slice.rb` 的 `verify_candidate!` 在發新憑證前，先找有沒有同 `receipt_id` 的既有憑證，有就**直接回傳它**：

```ruby
existing = rows.find { |r| r[:row_id] == receipt_id && r[:kind] == Verification::KIND }
return existing[:resource] unless existing.nil?
```

這行是 review NO_GO P1-4a 的修法。`receipt_id` 的 digest **不含** `issued_at`，但列的 canonical **含它**；
所以隔一秒重新查核會算出同一個 id、不同內容，被擋成 `PMR_IN_PLACE_ROW_OVERWRITE`。
拿掉這行，retry／重複查核在跨秒時會直接失敗。

## 缺口（S3 實測）

把那行改成 `nil`，**3a 167／3c 508／verification_seam 10／mcp_tool_calls 16 全綠**。

原因：`test_reverifying_the_same_candidate_is_idempotent_not_a_second_row`（`test/verification_seam.rb:140`）
兩次呼叫在**同一秒內**，`issued_at` 相同，所以不管有沒有那行都會過。
程式碼註解早就寫了這件事（「先前那條『重放是 idempotent』的測試會綠，純粹因為它跑在同一秒內」），測試卻沒有補。

## Scope（只做這件事）

加一條測試：**第二次查核的時鐘必須與第一次不同秒**，然後斷言
1. 第二次不 raise；
2. 回傳的 `receipt_id` 與 `issued_at` 都等於**第一次**那張（`issued_at` 是第一次查核的時刻，那才是事實）；
3. 憑證列數沒增加。

製造「不同秒」的方式二選一，**不得改產品碼**：
- 對該 runtime 實例暫時覆寫私有的 `now`（`define_singleton_method(:now)`），第一次回 T、第二次回 T+2 秒；
- 或 `sleep 1.1`（慢但最不依賴內部）。

## 驗收（兩條都要有證據）

```
① 新測試在現況程式碼上 GREEN
② 單點變異：把 verification_slice.rb 的
     return existing[:resource] unless existing.nil?
   改成 nil，**從原入口**跑 verification_seam（以及 3a／3c），新測試必須 RED，
   錯誤要是 PMR_IN_PLACE_ROW_OVERWRITE 或等價的重複列失敗。
   改前先 git diff 確認那一行真的被改到；驗完還原並確認 diff 乾淨。
③ 回歸全綠（基線的 3 項既有失敗不算：promotion_to_record 2、recall_bounded 1、
   validate_personal_memory_resource_contract）；git diff --check PASS
```

## 不做

- 不改 `verify_candidate!` 或任何產品碼；發現 bug 另開卡。
- 不順手補另外兩個存活變異（closeout 非 Hash、重複 `authorize!`）——已排為低優先／不處理。
- 不新增共用測試 helper。
- 不 push。

## 環境提醒

用 Ruby 3.4.10（`/opt/homebrew/opt/ruby@3.4/bin`），系統 Ruby 2.6 跑不起來：
`BUNDLE_GEMFILE=$PWD/Gemfile ruby -rbundler/setup test/verification_seam.rb`
（在 `product/personal-memory` 下）。

## 完成回報（2026-10-12）

只改 `test/verification_seam.rb`：新增 `test_reverifying_in_a_later_second_replays_the_first_receipt`，沒動任何產品碼。
時鐘用 `define_singleton_method(:now)` 搭配明確設定的 `clock`（不能用「第 N 次呼叫回第 N 個時間」，因為 journal 寫入也會呼叫 `now`）。

- ① 現況 GREEN：verification_seam 11 runs／38 assertions／0 failures。
- ② 變異（`return existing[:resource] unless existing.nil?` → `nil`，改前 diff 確認，驗完還原且 `git diff` 乾淨）：
  新測試 **RED**，錯誤 `PMR_IN_PLACE_ROW_OVERWRITE`；**舊的同一秒測試仍綠**——證明新測試才是承重的那條。
- ③ 回歸：3a 167／3b 87／3c 508／upstream 5；mcp_tool_calls 16；correction 22；gate_parity 12；governance_derivation 6；
  `git diff --check` PASS。基線的 3 項既有失敗（promotion_to_record 2、recall_bounded 1、resource_contract validator）沒變。

## 裁決（2026-10-13，外部 review）

**GO，測試債關閉。** 無 P0／P1／P2。`ad735de` 只有卡片＋測試、無產品碼變更；`git diff --check` PASS；verification_seam 11 runs／38 assertions 全綠。
reviewer 在 `/private/tmp` 隔離變異拿掉 `return existing[:resource] unless existing.nil?`：新跨秒測試 RED（`PMR_IN_PLACE_ROW_OVERWRITE`），
11 個測試中**只有這一條**出錯，證明舊的同秒測試抓不到、新測試才承重。不改 `verify_candidate!`，不再延伸 repair。
另外兩個低優先債（closeout 非 Hash、重複 `authorize!`）維持原裁決，不處理。
