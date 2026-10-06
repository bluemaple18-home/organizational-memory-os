---
id: PERSONAL-RECALL-BOUNDED-20261005
status: DONE（2026-10-06，repair-04 ＋ 測試債取得 GO）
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

## 狀態

```
2026-10-05  實作（8afb23c 後重做為單一 commit c3a5d81）
2026-10-05  第 1 輪 NO_GO：P1×5、P2×3 → repair-01
2026-10-05  第 2 輪 NO_GO：P1×1（pack 爆量）、P2×1 → repair-02
2026-10-06  第 3 輪 NO_GO：P1×1（execution log 可偽造）、P2×2 → repair-03
2026-10-06  第 4 輪 NO_GO：P1×1（pack_bytes 未算自身）、P2×1 → repair-04
2026-10-06  第 5 輪 **GO**：產品側結案，附一項非阻塞測試債（已於同輪補掉）
```

四輪 repair 的共同教訓：**我反覆交出「證據弱於宣稱」的東西。**
斷言可被註解騙、execution log 可被手寫、`pack_bytes` 不等於實際大小、
為了回答「哪些測試可能假綠」而加的測試自己就是假綠。

產生的兩個結構性防線：
- `test/surface_coverage.rb`：每一支對外表面都必須被**真的執行過**，
  且**只有自己 spawn 一條路**（外部紀錄路徑已移除，因為可偽造）
- 新測試一律帶**前置條件斷言**（「這個案例必須真的觸發 X」），
  並把其他退出路徑鎖成 0，否則案例會在不該綠時綠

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

## ⚠️ 2026-10-05 下午更正：前提變了

本卡上午寫的時候，`PersonalMemoryRecord` 不可能存在（`materialize_record`
永遠 raise），所以原本寫「召回回傳的是提案與你自己說過的話」。

**升格卡（`CARD-PERSONAL-PROMOTION-TO-RECORD-20261005`）已 GO，Record 現在
真的會產生。** 所以召回的對象是三種，而且必須分得清楚：

```
PersonalMemoryRecord      已查核、你已明確同意 → **真正的記憶**
PersonalMemoryCandidate   提案，未驗證未驗收 → 可召回但必須標示
```

**`closeouts.interview` 不在本卡範圍內** —— 本卡上午的版本把它列進來，但
Runtime 的召回只讀 `memory_rows`，`closeouts` 是另一張表。review 指出這個
宣稱與實作不符，所以撤掉宣稱而不是改寫驗收條文。要召回你每週回顧的原話，
另開卡（`closeouts` 的讀取路徑與 permission 決定都不同）。

原本「只有提案」那段前提已不成立，但**「必須標示未驗證」那條要求仍然成立**
——Candidate 被召回時不得與 Record 混為一談。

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
