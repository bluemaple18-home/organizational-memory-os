# 個人記憶線紅燈 repair：兩張卡 targeted review 交付包

**結論：兩張窄卡都做完，沒有動任何產品碼、沒有動 spec。請 review。**
但個人記憶線**還不能說全綠**：聚合 `validate_personal_memory_contract` 仍紅（第三個過期的 validator，見最後一節）。

## 卡 1｜`CARD-PERSONAL-REVIEW-QUEUE-TEST-CLOCK-DRIFT-20261013`（commit `af5835a`）

只改 `test/promotion_to_record.rb`、`test/recall_bounded.rb`。

- **根因**：測試把回顧時間寫死 `2026-10-10 09:00Z`（所屬期 anchor＝`2026-10-09T16:00+08:00`），資料卻用真實時鐘建立；
  `ReviewQueue.due` 規定候選 `created_at` 不得晚於 anchor，真實時間一過就被判「尚未到期」。
- **修法**：各定義 `SEED_AT`（10-05）與 `REVIEW_AT`（10-10）。資料建立走 `Inbox.import(now: SEED_AT)`（本來就有的參數），
  回顧走 `REVIEW_AT`。不是換成另一個固定未來日期。各加前置斷言：建立時間 ≤ 所屬期 anchor ≤ 回顧時間。
- **反證**（預載檔只改 `Time.now`；舊寫法取自 HEAD）：

| 假的真實時鐘 | 舊 promotion_to_record | 舊 recall_bounded | 新（兩支） |
|---|---|---|---|
| 2026-10-06 | 0 failures | 0 failures | 0 failures |
| 2026-10-13 | 2 failures | 1 failure | 0 failures |
| 2027-03-01 | 2 failures | 1 failure | 0 failures |

- 前置斷言承重：`SEED_AT` 改成 10-11，recall_bounded 恰好 2 個紅。
- 現況：promotion_to_record 16 runs／78 assertions／0 failures；recall_bounded 37 runs／174 assertions／0 failures。

## 卡 2｜`CARD-PERSONAL-RESOURCE-CONTRACT-VALIDATOR-STALE-20261013`（commit `069a059`）

只改 `scripts/validate_personal_memory_resource_contract.rb`。

- **根因**：validator 以集合相等要求 resources「剛好四個」；spec 後來合法長到八個
  （`60230d3`、`6aa40a3` 2026-10-05；`4f29313` 2026-10-06），所以自 10-05 起就是紅的。
- **為什麼不從 spec 動態推導**：spec 沒有機器可讀的「這是 PMCORE-02 的四個」標記，要加就得改 spec（卡上禁止）。
  所以改成「必要四個不可缺」。這四個名字就是 PMCORE-02 的定義，不是會漂移的第二份完整清單。
- **fail closed**：缺必要 resource 時，後面的 evaluator 會 `KeyError` 崩潰、吞掉訊息，所以在崩潰前先印出缺哪個並 `exit 1`。
- **證據**（暫存 spec，repo 的 spec 不動）：分別拿掉四個必要 resource，全部 `exit=1` 且印出 `缺：<名字>`；
  多加一個額外 resource → PASS；控制組（YAML 來回不改）→ PASS。舊 validator 在同樣 spec 上是 `KeyError` 崩潰、無明確訊息。
- 現況：`validate_personal_memory_resource_contract` PASS；drift gate 9 files byte-identical。

## 回歸

3a 167／3b 87／3c 508／upstream 5；verification_seam 11；promotion_repair_01 12；mcp_tool_calls 16；correction 22；
gate_parity 12；governance_derivation 6；`git diff --check` PASS。

## 沒做、但你需要知道

**第三個紅：`validate_personal_memory_scope_contract`。** 聚合底下 15 個 slice 逐一跑，只有它紅（其餘 14 個 PASS），
而且在這兩張卡動手前就已經紅（聚合只印最後一行，先前被遮住，我之前的盤點因此漏報）。
第 96 行仍斷言 `employee_memory_scope_modes.derived_from == [ownership_mode, visibility_scope]`；
但 `6481d7a`（2026-10-07，Owner 裁決統一 authority 方向）已把 `derived_from` 從 spec 刻意移除，改成 `derived_from_removed_rule`，
且 spec 寫明「a validator now rejects its reintroduction」。這支 validator 仍在要求被 Owner 裁決移除的欄位，需要另開卡。
**這不是 `visibility_scope` 兩套詞彙那個待裁事項**（那個我沒碰）；它是一個已有裁決、validator 沒跟上的過期斷言。

`surface_coverage` 不是紅燈（6 runs／21 assertions／0 failures，約 502 秒），沒動。
B4、D1～D3、visibility_scope、PM-INTRO、taskref、其他舊卡狀態：都沒碰。

## 第三張：scope validator（CARD-PERSONAL-SCOPE-VALIDATOR-STALE-20261013）
只改 scripts/validate_personal_memory_scope_contract.rb 一行：必須有 derived_from → 不得有 derived_from。
scope PASS、聚合 PASS；反證（spec 副本加回 derived_from）→ RED。產品碼、spec 未動。
