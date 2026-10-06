---
id: PERSONAL-CORRECTION-20261006
status: DONE（2026-10-06，repair-03 ＋ 測試債取得 GO）
type: implementation
lane: single（CC 做全部，GPT review）
traces: SSP-293（ACCEPTED_GO_20260909）、correction_flow、core_invariant
        CORRECTION_CREATES_REVISION_NOT_HISTORY_ERASURE
---

# 改掉記錯的

👉 [假設與目標確認]

- **目標**：一筆已經收進記憶的東西記錯了，使用者要能作廢它或換成新的，
  而且**舊的不會消失**——歷史不得被抹掉。
- **邊界**：不做組織層的更正、不做自動偵測矛盾、不改既有 Record 的列。
- **驗收**：見下方 Acceptance。

## 契約怎麼說（全部從 `correction_flow` 讀，不發明）

```
steps              CORRECTION_EVIDENCE → CORRECTION_PROPOSAL → VERIFY
                   → ACCEPT → AMEND_INVALIDATE_OR_SUPERSEDE
correction_kinds   AMEND → SUPERSEDED
                   INVALIDATE → INVALIDATED
                   SUPERSEDE → SUPERSEDED
gate               verification_status 必須 PASS，且要有
                   verification_receipt_ref ＋ personal_acceptance_ref
supersede_requires_new_record_ref   true（SUPERSEDE 必須指名新的那一筆）
immutable_receipt  true
forbidden          history_erasure／in_place_record_overwrite／
                   skip_verification／skip_acceptance／receipt_mutation
history_erasure    forbidden
```

契約的 statement：

> The old record is never overwritten in place — it moves to the lifecycle
> status mapped from correction_kind, and SUPERSEDE also records a distinct
> new_record_ref. The receipt is immutable and always keeps old_record_ref;
> history is never erased.

## ⚠️ 關鍵設計決定：「移到新狀態」不是改那一列

契約說舊記錄「moves to the lifecycle status mapped from correction_kind」，
但同一份契約的 `forbidden` 也列著 `in_place_record_overwrite`，而且 store
**用 SQLite trigger 擋住 UPDATE**（我在召回卡實測過，直接 ConstraintException）。

所以「移到新狀態」**不能**解讀成改那一列。沿用升格卡與召回卡已經立好的做法：

```
Record 那一列的 record_status 永遠是建立當時的 ACTIVE（append-only 的事實）
「現在是 SUPERSEDED／INVALIDATED」由 MemorySupersessionReceipt 表達
現況一律經 EffectiveState 推導——那是單一來源
```

這同時滿足 `history_erasure: forbidden`：舊列原封不動留著，
receipt 永遠保有 `old_record_ref`。

**本卡要把 `EffectiveState` 從「candidate 的現況」擴到「record 的現況」。**

## Scope（measured minimum）

```
C1  MemoryCorrectionProposal   契約的 8 個必填欄位；correction_evidence_refs
                               必須解析得到（不是 present?）
C2  更正也要走查核與確認        gate 明定 PASS ＋ 兩個 ref；重用既有的
                               verify／acceptance_question／accept，不另造一套
C3  MemorySupersessionReceipt  契約的 10 個必填欄位；immutable；
                               永遠保有 old_record_ref
C4  三種 kind 的狀態映射        AMEND/SUPERSEDE → SUPERSEDED，
                               INVALIDATE → INVALIDATED；映射從契約讀
C5  SUPERSEDE 必須指名新記錄     supersede_requires_new_record_ref
C6  EffectiveState 擴到 record  ACTIVE／SUPERSEDED／INVALIDATED，單一來源
C7  召回要跟著                  作廢的不再召回；被取代的指向新的那一筆
C8  入口                        MCP ＋ CLI，與升格同樣的三步形狀
```

## 不做（明確排除）

- 不改既有 Record 的列（違反 `in_place_record_overwrite`）
- 不刪任何列（違反 `history_erasure`）
- 不自動偵測矛盾（那是 `MemoryConflictSet`，另一條線）
- 不做組織層更正

## Acceptance

```
A1  作廢之後，召回不再回傳那一筆，但**它仍在資料庫裡**（從 SQLite 直接驗）
A2  取代之後，召回回傳新的那一筆，而舊的查得到且指向新的
A3  receipt 的 10 個必填欄位齊全，缺一即 FAIL
A4  跳過查核 → 拒絕（skip_verification）
A5  跳過確認 → 拒絕（skip_acceptance）
A6  查核不是 PASS → 拒絕
A7  SUPERSEDE 沒有新記錄 ref → 拒絕
A8  試圖改既有 Record 的列 → 拒絕（in_place_record_overwrite）
A9  試圖刪任何列 → 不存在這條路徑（原始碼斷言）
A10 generic write 偽造 supersession receipt → 拒絕
A11 correction_evidence_refs 解析不到 → 拒絕（不是 present?）
A12 每一條測試都帶前置條件斷言，並把其他退出路徑鎖成 0
    （召回卡五輪的教訓：案例要證明它宣稱的那件事）
```

**A1／A2 必須從 SQLite 直接讀回來驗**，不得只看 CLI 或 API 的輸出
（沿用升格卡 Owner 的裁決：不能只改狀態或顯示成功）。
