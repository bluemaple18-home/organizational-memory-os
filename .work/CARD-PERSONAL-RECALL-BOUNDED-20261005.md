---
id: PERSONAL-RECALL-BOUNDED-20261005
status: OPEN
type: implementation
lane: A
mainline: CC
traces: SSP-292（ACCEPTED_GO_20260909）、recall_context_pack
---

# 召回：讓 AI 自己把相關的舊記錄帶出來

👉 [假設與目標確認]

- **目標**：AI 在對話中能依當下話題，自動帶出使用者**自己**存過的相關記錄，
  並明確標示那些東西「還沒驗證過」。
- **邊界**：不做向量索引、不做 LLM 呼叫、不做跨人／跨組織搜尋。
- **驗收**：見下方 Acceptance。

## 為什麼要做這張（真正的理由）

**不是因為「鏈上還有一格」。是因為現在這條路的形狀本身違反契約。**

現在 MCP 的 `personal_memory_read` 的 **schema 是空的** ——
它把該身分能看到的**所有列全部回傳**，然後讓模型自己挑。

契約明寫禁止這個形狀：

```
recall_context_pack.unrestricted_global_personal_memory_search = forbidden
SSP-292 root question：「不存在 search-all-then-prompt-guard 路徑」
```

今天 store 裡只有 1 筆，所以看不出問題。**到 500 筆時，這條路同時是
context budget 災難和契約違反。**

## ⚠️ 必須先講清楚：現在「叫得出來」的只有兩種東西

```
PersonalMemoryRecord   **不可能存在** —— materialize_record 永遠 raise
                       PMR_RECORD_MATERIALIZATION_UNAVAILABLE（fail-closed，
                       A3/A4/A5 DEFERRED D6），所以沒有任何「已驗證的記憶」
PersonalMemoryCandidate  提案（未驗證、未驗收）
closeouts.interview      使用者自己回答過的話
```

真人那次測試的 store 實測：`PersonalMemoryCandidate` 1 筆、
`MemorySupportLink` 1 筆、`closeouts` 2 筆、**Record 0 筆**。

**所以本卡交付的召回，回傳的是「提案」與「你自己說過的話」，不是
「已驗證的記憶」。** 文案與 pack 都必須這樣標示 ——
依 Owner 既有裁決：不得冒稱已完成 verification／promotion。

這是**誠實的最小可用**，而不是縮水：真人測試裡最有價值的那句
「不用標成需要公司知道」正是 interview 的內容。

## Scope（measured minimum）

```
S1  Recall 請求契約      intent／requester_identity／requester_scope／context_budget
S2  permission 先於選取   permission_decision_before_selection 為真，
                        且 permission_decision_covered_memory_refs 覆蓋所有被選列
S3  bounded 選取          在該身分自己的列上做，依 intent 關鍵詞 ＋ 新近度；
                        **不得先取全部再交給模型過濾**
S4  Pack 必填欄位         pack_id／request_ref／selected_memories／source_refs／
                        applicability／freshness／permission_intersection_refs／
                        not_applicable_filtered_count／omitted_or_gap_notice／
                        budget_usage
S5  未驗證標示            每一筆都帶 verification_status／acceptance_status 原值，
                        pack 層另有一句明文：這些是提案與你的回答，尚未驗證
S6  超預算／無結果        明確 gap notice，不得靜默截斷
```

## 不做（明確排除）

- 向量／語意索引（關鍵詞 ＋ 新近度已足夠驗證形狀）
- 跨身分、跨 tenant、全域搜尋
- 自動把召回結果寫回 store
- 動 `personal_memory_read`（它是既有 surface，另卡處理收斂）

## Acceptance

```
A1  Runtime 層有 recall 入口，journal 留下 STORE_READ
A2  permission_decision 在選取之前產生，且可從 pack 驗證覆蓋關係
A3  intent 不同 → 選到的列不同（不是回傳全部）
A4  pack 的 13 個必填欄位齊全，缺一即 FAIL
A5  Record 仍然 0 筆的情況下也能運作，且 pack 明示未驗證
A6  超 budget 與零結果各有 gap notice
A7  從 ZIP 安裝的沙箱裡，真人用一般對話能讓 AI 自己帶出舊記錄
```

**A7 需要 Owner 參與**（準備測試入口與預期結果後再請 Owner 對答）。
