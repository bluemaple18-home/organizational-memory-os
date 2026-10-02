# CARD｜B4 前置接點 — comparison derivation 的產品 seam

```
status   DEFERRED（Owner 裁決 2026-10-02：H1，且整個 B4 一起 deferred）
opened   2026-10-02
owner    A 線
blocks   B4（closeout 分類）
source   B2 接點 review，B 線一次講完 B4 的缺口
```

## 1. 兩個 A 線缺口，查證過了

### 1.1 `historical_comparison_derivation.rb` 不在產品 artifact 裡

```
實際位置   <repo>/scripts/lib/historical_comparison_derivation.rb
installer  GOVERNANCE_FILES 只配送 2 份 spec ＋ 7 支 evaluator：
           omos_contract_helpers / host_session_binding_shape /
           personal_memory_resource_evaluator / weekly_closeout_history /
           minimal_evidence_package_shape / runtime_log_oracle /
           personal_memory_host_binding
```

B4 要用的那支**不在這七支裡**，所以安裝後的 artifact 根本沒有它。
B 線在裝好的環境裡 `require` 不到。

### 1.2 `Contract` 沒有包裝 comparison 的產品 seam

`Contract` 目前只暴露 `disposition_categories`（`contract.rb:154`）。
那支 derivation 的公開介面是：

```
compute_signals(run)
historical_comparison_failure(run, material_dimensions)
classify(run, dispositions)
```

三者都沒有產品側的包裝。B 線直接 `require` repo 路徑等於繞過 artifact
邊界（Slice C 的 drift gate 也管不到）。

## 1.5 Owner 裁決（2026-10-02）

**H1，而且整個 B4 一起 deferred。**

§2 的第八支 evaluator 與 Contract seam **現在也不實作** ——
理由是不建立**無 consumer 的 dormant seam**。E（關帳在場確認）只是在場確認，
**不解鎖 A3／A4／A5，也不解除 B4 的依賴**。

所以下面的 §2 是**重啟時的工作清單**，不是現在要做的事。

## 2. 重啟時要做的事（A 線，現在不做）

1. 把 `historical_comparison_derivation.rb` 加進 `GOVERNANCE_FILES`，
   成為第 8 支配送的 evaluator。**byte-identical** 複製，與現有七支同形狀，
   讓 Slice C 的 drift gate 逐路徑比對仍然成立。
2. 在 `Contract` 加產品 seam 包裝 `historical_comparison_failure`／
   `classify`／dimensions／dispositions。**薄包裝，不改判定邏輯。**
3. 驗收：B 線在**安裝後的 artifact**（不是 repo）裡能取得這些 seam；
   drift gate 仍然綠；配送檔數由 7 變 8 有明確斷言（不是靜默增加）。

## 3. 已裁決：H1（等 Record materialization 有真實 consumer）

契約要求 comparison 有 `prior_record_ref`。而 `040196c` 之後
**Record materialization 全面 fail closed** —— 沒有任何 Record 存在。

所以 B4 落地後，**所有新資料只會得到 `UNSEEN`**。分類器會是對的，
但永遠只走一條分支。

B 線明確說了：**不會自行把 Candidate 當 prior Record。** 那是對的。

### 三個選項

| | 做法 | 代價 |
|---|---|---|
| **H1** | **等 Record materialization 有真實 consumer**（＝ A5＋A3＋A4，觸發條件是 A6／E 定案）。B4 先不開工 | B4 繼續卡著。但 B3／B5 已 APPROVE，B1／B2 可做，所以 B 線不會全停 |
| **H2** | **Owner 明確改契約**，允許其他既有物件（例如前一個 Candidate 或前一次 closeout）作為 prior | 改契約，屬 `PRODUCT_FIT_TRIGGER`。而且要想清楚語意——Candidate 是提案，拿它當「歷史事實」比較，結論的可信度不同 |
| **H3** | **B4 先做分類器接線，驗收只到 `UNSEEN` 一條分支**，其餘分支標 DEFERRED | 會交出一個只驗過一條分支的東西。那是我這幾輪反覆被擋下的形狀（宣稱有保護但只測過一條路），我不建議 |

### 裁決結果：H1（Owner 2026-10-02）

理由不是保守，是 **H3 會重複一個已知錯誤**，而 **H2 改的是契約語意**——
「拿提案當歷史事實」這件事的影響比 B4 本身大，不該為了解鎖一張卡而改。

H1 的代價是 B4 等著，但 B 線還有 B1／B2 可做，不會全停。

## 4. 不在範圍

- 不改 derivation 本身的判定邏輯（§2 是薄包裝與配送）
- 不碰 Record materialization 的 fail closed（那是 DEFERRED D6）

## 6. 重新啟動的觸發條件

與 `CARD-PERSONAL-READ-AUTHORITY-DEFERRED` 的 D6 相同，**兩個都要成立**：

- A6／E 方案**定案**（注意：**關帳在場確認不算**——它不解鎖 A3／A4／A5）
- receipt issuance 有**真實 consumer**

在那之前 B4 不開工，§2 的 seam 也不先建。
