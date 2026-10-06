# repair-02 複審交付包｜原子落地、精確重放，與 gate 對照表

```
base       1540845
review     9e187b1
card       .work/CARD-PERSONAL-CORRECTION-20261006.md
輪次        第 2 輪 NO_GO → repair-02。**見 §1 的 Hard Stop**
```

## 0. 結論

**P1 修掉，兩個測試缺口也補了。**

**而且我停下來處理了根因**：Q4 找到的是第三個「升格有、更正沒有」的 gate，
所以除了修這一條，我立了一支 gate 對照表，不再等第四個被你找到。

## 1. ⚠️ Hard Stop：同一個根因第三次

```
第 1 輪 P1-1   subject 綁定         升格有、更正沒有
第 1 輪 P1-2   store 的唯一性       沒被用上
第 2 輪 P1     原子落地＋精確重放   升格有、更正沒有
```

**三次都是你替我找出來的。** 第三次之後不該再等第四個，所以：

`test/gate_parity.rb` —— 兩條路徑的 gate 對照表，**每一格都是真的行為斷言**，
不是原始碼字串比對（那是 `surface_coverage` 第一版犯過的錯）。

| | gate |
|---|---|
| 1 | 查核憑證必須是為這個 subject 發的 |
| 2 | 查核沒 PASS 連問都不准問 |
| 3 | 必須問過才能記答案 |
| 4 | `decided_by` 必須是 USER |
| 5 | generic write 不得偽造那張 receipt |
| 6 | 原子落地——失敗時不留半套 |
| 7 | 完全相同的請求可以重放 |
| 8 | 拒絕留痕但不生效 |

每一條都在**升格側與更正側各驗一次**。清單長度寫死（8），所以加第三條需要
使用者同意的路徑時，少一格就轉紅。

## 2. P1 的兩個反例

### 反例一：成功的請求不能重試

原本先檢查 target effective，所以**第一次其實成功的請求、逾時後原封不動重送
會收到 `PMR_CORRECTION_TARGET_NOT_EFFECTIVE`** —— 它已經不 effective，正是因為
那次請求成功了。

修法：把精確重放的辨識移到 effective 檢查**之前**。

### 反例二：失敗留下半套 acceptance

SUPERSEDE 少帶 `new_record_ref` 時，系統留下「使用者已接受這次更正」而更正
沒生效（acceptance 1→2、supersession 0）。

修法：ACCEPTED 路徑把 acceptance 與 supersession **兩列一起 prepare、一次
commit**；DECLINED 仍只存 acceptance。supersession 的 `personal_acceptance_ref`
要解析得到，所以 acceptance 當 pending 餵進判定 —— 與升格的 Record／links
同一做法。

## 3. ⚠️ 我自己用變異抓到的兩件事

這兩件如果沒跑變異就交，這份交付包會帶著兩句證明不了的話。

### ① 重放判定是時間相依的 —— 同一個坑第二次

我第一版比對**整個 receipt**，但它帶 `chronology.created_at`：

```
同秒內重試     → 綠
隔 1.2 秒重試  → PMR_CORRECTION_TARGET_NOT_EFFECTIVE（你報的 bug 回來了）
```

**與 verification／acceptance 兩種 receipt 在 repair-01 P1-4a 被抓到的是同一個
坑。** 改成比 `receipt_id` 並回傳既存那張（id 是有意義欄位的內容位址，
時刻保留第一次的）。兩支測試都改成**跨過秒邊界**。

### ② 「兩列同一交易」原本沒有測試承重

把兩列拆成各自 commit，既有測試**仍然全綠** —— 因為那些失敗都發生在落地之前
（`receipt_problem` 階段）。

補一條在**第二個 INSERT** 注入失敗的行為測試，並帶前置條件斷言
（`assert_operator calls, :>=, 2`，注入必須真的被觸發）。
之後那個變異轉紅。

## 4. 兩個你指出的測試缺口

1. `test_the_store_itself_allows_only_one_receipt_per_target` **名稱宣稱測
   store、實際只搜尋原始碼字串**。改成行為測試：兩個獨立 Runtime 連同一個
   store，各自在 target 還有效時走到 question，第二個 apply 必須被擋且不留半套。
2. `supersede_without_new_record_ref` 補上「acceptance 也不得增加」（你的 Q3）。

## 5. 收斂判定

```
產品側  第 1 輪 P1×2 → 第 2 輪 P1×1 → 本輪修完無新 P1 → 收斂
根因側  「既有保護沒套到新路徑」連三次 → **不再逐個補，立 gate 對照表**
測試側  本輪自己抓到兩條不承重的測試（時間相依、交易未被覆蓋）
```

## 6. 回歸

```
3a 164/164   3b 87/87   3c 508/508   upstream 5/5
三個 validator PASS   drift 9 files PASS
g6 32+6   verification_seam 10   promotion_to_record 15
promotion_repair_01 12   recall_bounded 36   mcp_tool_calls 16
correction 22   gate_parity 9
```

> `surface_coverage` 本輪未重跑（16 分鐘，且本輪沒有新增對外表面）。
> 你上輪也說它無法觀測這個交易缺口。

## 7. 仍未處理

1. **AMEND 的產品語意**我仍不確定。
2. **`runtime.rb` 1200+ 行**、evaluator 588 行。重構卡已開。
3. **更正沒有真人驗收。**
4. 分詞、`relevance` 權重、CLI 六支欠債、`closeouts.interview` 的召回。

## 8. 請你回答

```
Q1  §1 的八條 gate 有漏掉哪一條嗎？
Q2  §3.1 那類「同秒才綠」的時間相依，還有哪幾條測試可能有同樣問題？
Q3  §2 把重放辨識移到 effective 檢查之前，有沒有讓「內容不同的第二次更正」
    被誤認成重放？
Q4  更正這條路還有哪一個 gate 是「升格有、更正沒有」？
```
