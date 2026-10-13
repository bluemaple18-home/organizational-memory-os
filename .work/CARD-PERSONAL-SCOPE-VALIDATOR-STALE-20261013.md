# CARD-PERSONAL-SCOPE-VALIDATOR-STALE-20261013

狀態：CLOSED（GPT targeted review GO，2026-10-13）

## 目標
`validate_personal_memory_scope_contract.rb` 第 96 行仍要求 `derived_from == [ownership_mode, visibility_scope]`，
但 6481d7a（Owner 裁決 2026-10-07）已刻意移除該欄位並要求其不得重現。修 validator，不修 spec。

## 範圍
- 只改 `scripts/validate_personal_memory_scope_contract.rb`：舊斷言改成「`derived_from` 不得存在」。
- 不複製 canonical_source / derived_fields 規則（runtime validator 已承重）。
- 不動產品碼、不動 spec、不碰 visibility_scope 詞彙問題。

## 驗證
- scope validator：PASS；聚合 `validate_personal_memory_contract.rb`：PASS（全綠）。
- 反證：spec 副本加回 `derived_from` → validator 印出 FAIL（RED）。
