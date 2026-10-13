---
id: PERSONAL-REVIEW-QUEUE-TEST-CLOCK-DRIFT-20261013
status: CLOSED（GPT targeted review GO，2026-10-13）
type: test-debt
lane: single（Sonnet 實作，GPT targeted review）
traces: 盤點紅燈根因查證（2026-10-13）；Owner 指示開窄卡
---

# 三個測試把「回顧時間」寫死，資料卻用真實時鐘建立

## 事實（已實測）

`ReviewQueue.due` 規定候選的 `created_at` 不得晚於該期 anchor。以下三個測試把回顧時間寫死成 `Time.utc(2026, 10, 10, 9)`
（所屬期 anchor = `2026-10-09T16:00+08:00`），但候選是用**真實時鐘**建立（Inbox 匯入的 `now:` 預設 `Time.now.utc`）。
真實時間一過 anchor，候選就被判成「尚未到期」：

- `promotion_to_record`：`test_neither_starting_a_review_…_creates_a_record`（:162）、`test_a_promoted_candidate_is_no_longer_proposed_for_review`（:296）
- `recall_bounded`：`test_a_promoted_candidate_drops_out_of_the_weekly_queue`（:696）

暫存副本把固定日期改成 10-17／11-20 後全綠，證明是時間漂移而非產品行為。

## Scope（只做這件事）

只改這兩支測試檔。測試資料的建立時間與回顧時間**都從同一個固定時鐘推導**：不得改成「另一個固定未來日期」。
保留原本測試語意；加一條前置斷言，明寫「資料建立時間 ≤ 回顧時間所屬期的 anchor」。

## 驗收

```
① 現況 GREEN：promotion_to_record 15 runs／74 assertions／0 failures；recall_bounded 0 failures
② 反證：用預載檔改寫 Time.now（不改產品碼、不改系統時間），把「真實時鐘」撥到 2026-10-06／2026-10-13／2027-03-01，
   舊寫法（HEAD）在 10-13、2027-03-01 紅、新寫法三個時點全綠
③ 回歸全綠；git diff --check PASS
```

## 不做

不改產品碼、不改 `ReviewQueue`；不碰其他測試；不整理其他卡。

## 完成回報（2026-10-13）

只改 `test/promotion_to_record.rb`、`test/recall_bounded.rb`，沒動產品碼。

**做法**：兩支各定義 `SEED_AT = 2026-10-05 09:00Z`、`REVIEW_AT = 2026-10-10 09:00Z`。資料建立時間走 `Inbox.import(now: SEED_AT)`
（產品本來就有的參數），回顧時間走 `REVIEW_AT`；不再依賴真實時鐘。各加一條前置斷言
`test_the_test_clock_puts_the_seed_before_the_review_anchor`（建立時間 ≤ 所屬期 anchor ≤ 回顧時間）。
`promotion_to_record` 的 `with_seeded` 全部改用 `SEED_AT`；`recall_bounded` 的 `seed` 只有週佇列那個測試傳 `at: SEED_AT`，
其他測試維持真實時鐘（避免動到它們的排序斷言）。

**證據**
- ① 現況：promotion_to_record 16 runs／78 assertions／0 failures；recall_bounded 37 runs／174 assertions／0 failures。
- ② 反證（預載檔只改 `Time.now`，不動系統時間與產品碼；舊寫法取自 HEAD）：

| 假的真實時鐘 | 舊 promotion_to_record | 舊 recall_bounded | 新（兩支） |
|---|---|---|---|
| 2026-10-06 | 0 failures | 0 failures | 0 failures |
| 2026-10-13 | **2 failures** | **1 failure** | 0 failures |
| 2027-03-01 | **2 failures** | **1 failure** | 0 failures |

- 前置斷言承重：把 `SEED_AT` 改成 10-11（晚於 anchor），recall_bounded 恰好 2 個紅（前置斷言＋佇列測試）。
- ③ 回歸：3a 167／3b 87／3c 508／upstream 5；verification_seam 11；promotion_repair_01 12；mcp_tool_calls 16；correction 22；
  gate_parity 12；governance_derivation 6；`git diff --check` PASS。

**沒做**：沒改 `ReviewQueue`；`promotion_to_record` 裡第二筆候選（約 :193）仍用真實時鐘，它不經過 due 判斷。
