---
id: PERSONAL-RESOURCE-CONTRACT-VALIDATOR-STALE-20261013
status: CLOSED（GPT targeted review GO，2026-10-13）
type: validator-debt
lane: single（Sonnet 實作，GPT targeted review）
traces: 盤點紅燈根因查證（2026-10-13）；Owner 指示開窄卡
---

# validator 仍斷言「resources 剛好 4 個」，spec 已是 8 個

## 事實（已實測）

`scripts/validate_personal_memory_resource_contract.rb` 以集合相等斷言 `personal_memory_resource_contracts.resources`
必須剛好是 PMCORE-02 的四個（Candidate／Record／MemorySupportLink／MemoryConflictSet）。
spec 後來合法新增了 `VerificationReceipt`、`AcceptanceReceipt`（60230d3、6aa40a3，2026-10-05）與
`MemoryCorrectionProposal`、`MemorySupersessionReceipt`（4f29313，2026-10-06）。
validator 最後修改是 2026-09-19，所以此後它與聚合的 `validate_personal_memory_contract` 一直是紅的（唯一失敗就是這一條）。

## Scope

修 **validator 的過期假設**，不改 spec、不改產品行為。
正確 invariant 先查證再定：是「至少包含必要的四個」，還是由 spec 動態推導。
優先避免再手寫第二份會漂移的完整清單。

## 驗收

```
① 現況：validate_personal_memory_resource_contract、validate_personal_memory_contract 皆 PASS
② 負例（變異）：從 spec 的暫存副本拿掉四個必要 resource 之一，validator 必須 FAIL；
   原本的「缺 resource」防護沒有被削弱
③ git diff --check PASS；其他 validator、drift gate 不變
```

## 不做

不改 spec；不改產品碼；不順手改 validator 的其他斷言；不整理其他卡。

## 完成回報（2026-10-13）

只改 `scripts/validate_personal_memory_resource_contract.rb`，沒動 spec、沒動產品碼。

**查證**：spec 沒有任何機器可讀的「這是 PMCORE-02 的四個」標記，所以無法由 spec 動態推導（要加標記得改 spec，本卡禁止）。
正確 invariant 是「必要的四個一定要在，其他可以多」。四個名字本來就是 PMCORE-02 的定義，不是會漂移的第二份完整清單。

**修法**：集合相等 → 缺漏檢查（`必要四個 − spec 實際` 必須為空），訊息列出缺哪個。缺必要 resource 時直接 fail closed：
後面的 evaluator 會因 `KeyError` 崩潰而吞掉訊息，所以在崩潰前先印出並 `exit 1`。

**證據**
- ① 現況：`validate_personal_memory_resource_contract` PASS。
- ② 負例（暫存 spec，repo 的 spec 不動；改前先確認暫存檔真的被改到）：分別拿掉四個必要 resource 各一次，
  全部 `exit=1` 並印出 `必須包含四個 PMCORE-02 resources；缺：<名字>`。
  舊 validator 在同樣的 spec 上是 `KeyError` 崩潰、沒有明確訊息。
- ③ 反向：暫存 spec 多加一個 `ExtraFutureResource`（深拷貝）→ PASS；控制組（YAML 來回、不加）→ PASS。
- drift gate 9 files byte-identical；`git diff --check` PASS。

**發現但沒修（不在本卡範圍）**：修完後聚合 `validate_personal_memory_contract` 仍紅。逐一跑 15 個 slice，
**只有 `validate_personal_memory_scope_contract` 紅**（其餘 14 個 PASS），而且它在本卡動手前就已經紅
（聚合只印最後一行，先前被遮住）。原因：它第 96 行仍斷言 `employee_memory_scope_modes.derived_from == [ownership_mode, visibility_scope]`，
但 `6481d7a`（2026-10-07，Owner 裁決統一 authority 方向）已把 `derived_from` 從 spec **刻意移除**，
改成 `derived_from_removed_rule`，且 spec 寫明「a validator now rejects its reintroduction」。
也就是這支 validator 仍在要求被 Owner 裁決移除的欄位。需要另開卡，等 Owner 決定。
