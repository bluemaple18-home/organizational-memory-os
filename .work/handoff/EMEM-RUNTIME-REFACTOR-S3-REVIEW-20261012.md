# runtime.rb 重構 S3（查核切片）review 交付包

**結論：查核那組方法搬進 `runtime/verification_slice.rb`，行為不變。請 review。**
`runtime.rb` 721 → 573 行（仍高於 400 門檻，見「還沒做的」）。

## 搬了什麼

原 `runtime.rb` 390–538 行，逐字搬移、僅縮排 +2（已用 diff 對 `HEAD` 驗證：除外層 module 包裝外零差異）：
`reject_caller_issued_receipt!`、`verify_candidate!`、`resolve_verification_receipt!`、
`evidence_resolver`、`evidence_only_resolver`、`envelope_for`（仍是 private）。

三個錯誤碼常數（`RECEIPT_CALLER_ISSUED`、`CANDIDATE_UNKNOWN`、`RECEIPT_SELF_INCONSISTENT`）
留在 `runtime.rb` 本體，理由同 S2（常數查找不跨兄弟 module）。
`runtime.rb` 只多兩行：`require_relative` 與 `include VerificationSlice`。

## 順手收掉 S2 的兩個 P3

1. `conformance_3a.rb`：刪掉沒被使用的 `rt_src`；切片下限斷言加上 `verification_slice.rb`。
2. `governance_derivation.rb`：改成遞迴掃 `lib/omos/**/*.rb`，名稱「anywhere」與保證一致（仍 0 failures）。

## 證據

- **其他讀 runtime 原始碼的測試**：已逐一確認都用 `runtime/*.rb` glob（3a、correction、promotion_to_record、governance_derivation），
  gate_parity 用 `source_location`，會跟著方法走。沒有變盲的點。
- **單點變異，透過原入口**：拿掉 `verify_candidate!` 裡「候選不存在就拒絕」那行 →
  `verification_seam` **1 failure（RED）**；還原後回綠。改前用 diff 確認真的套上。
- **回歸**（Ruby 3.4.10／Bundler）：3a 167／3b 87／3c 508／upstream 5；verification_seam 10；promotion_repair_01 12；
  mcp_tool_calls 16；correction 22；gate_parity 12；governance_derivation 6（153 assertions）；g6_review_entry 6；
  g6_skill_registration 32；drift gate 9 files byte-identical；runtime_contract validator PASS；`git diff --check` PASS。

## 回歸裡「不是綠」的三項（都不是這片造成的）

在**未改動的 HEAD** 上跑出完全相同的結果：
- `promotion_to_record` 2 failures（週複查佇列相關）、`recall_bounded` 1 failure（`test_a_promoted_candidate_drops_out_of_the_weekly_queue`）。
  看起來與日期有關，今天是 2026-10-12；**沒有調查根因**。
- `validate_personal_memory_resource_contract` FAIL「必須定義四個 PMCORE-02 resources」（連帶 `validate_personal_memory_contract` FAIL）。**沒有調查**。
- `surface_coverage.rb` 跑起來會卡住（不在母卡回歸清單，我停掉了），**沒有調查**。

## 變異沒抓到的（只記錄，沒動）

下面三個變異**全部存活**：拿掉 `verify_candidate!` 開頭的 `authorize!`（因為 `read_rows` 本身會授權，屬重複防線）；
拿掉「重放既有憑證」那行；拿掉 `RECEIPT_SELF_INCONSISTENT` 的 raise（正常流程不會觸發的備援）。
搬移是逐字的，所以這是**搬移前就存在的覆蓋缺口**，不是搬移造成的。要補另開卡。

## 還沒做的

`runtime.rb` 仍 573 行。剩下的是母卡列為「不可動」的授權 seam 與寫入入口，以及召回／關帳；
是否還要再切、切哪一塊，需要 Owner 裁決，我沒有擅自開。

## 裁決（2026-10-12，外部 review）

**GO，S3 收尾。** 無新的 P0／P1／P2。reviewer 獨立確認：查核區段去掉包裝後 0 diff；公開／private 性與三個常數維持；
自行拿掉「候選不存在就拒絕」那行，`verification_seam` 立即 RED；`promotion_to_record` 2、`recall_bounded` 1、
兩個 validator 的失敗在父版 `821d419` 重現相同，非 S3 引入。
三個存活變異不併回本卡；**「重放既有 receipt」那條值得另記一張測試債**（可能打壞 retry／idempotency）。
下一片裁決：S4 closeout；授權／寫入先不碰；recall 不單獨搬（核心早在 `Recall` 模組，只是薄 wrapper）。
