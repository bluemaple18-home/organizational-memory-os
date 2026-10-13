---
id: PERSONAL-RESOURCE-CONTRACT-VALIDATOR-STALE-20261013
status: OPEN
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
