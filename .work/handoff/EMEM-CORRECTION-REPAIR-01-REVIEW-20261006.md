# repair-01 複審交付包｜更正的兩條 P1

```
base       4f29313
review     1540845
card       .work/CARD-PERSONAL-CORRECTION-20261006.md
輪次        第 1 輪 NO_GO → repair-01
```

## 0. 結論

**兩條都修掉，我自己先重現過。沒有爭論。**

P1-1 特別難看：**升格那條路早就有 subject 比對，我做了卻沒套到更正。**

## 1. P1-1：PASS receipt 沒有綁當前提案

### 我自己重現的

```
B 自己的查核=FAIL　A 的查核=PASS
❌ B 用 A 的 receipt 成功產生問句
而且留下了 ACCEPTANCE_REQUESTED（2 筆）
```

### 修法

抽一支 `correction_verification!`，**與升格的 `verification_row!` 同形狀**，
`question` 與 `apply` 兩個入口都走它。

**解析發生在 journal 之前** —— 你明確指出「被拒時不得留下
`ACCEPTANCE_REQUESTED`」，因為留了的話之後的 apply 會找到一筆不該存在的紀錄。

### 反驗

```
✅ PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT
   ACCEPTANCE_REQUESTED 沒增加：✅
```

## 2. P1-2：已失效的記憶可被連續更正，同秒造成狀態分裂

### 你說「修法不能只提高時間精度」—— 我做成結構性保證

```
① supersession receipt 的 idempotency key 綁 **target record**，不綁 receipt id
   → 第二張內容不同的 receipt 被 store 自己擋成
     PMR_IDEMPOTENT_REPLAY_CREATED_SECOND_ROW
   → 不靠時間精度，而且涵蓋並行競爭（兩個 process 同時 apply 只有一個落地）

② propose 與 apply 都檢查 target 現在仍 effective
   apply 是**承重入口**：question 與 apply 之間可能已有別的更正生效，
   只靠 question 那次檢查不夠
```

**因為一個 target 只會有一張 receipt，同秒 tie-break 的問題自然消失**
（不再有 tie）——我沒有去動時間精度。

### 反驗

```
作廢後再提案更正 → ✅ PMR_CORRECTION_TARGET_NOT_EFFECTIVE
並行競爭（兩份都在有效時問過，A 先生效）→ ✅ B 被擋
receipt 筆數=1　EffectiveState=INVALIDATED（與回報值一致）
```

## 3. ⚠️ 一條舊測試原本是靠 bug 才過的

`test_only_supersede_carries_a_new_record_ref` 在**同一筆記憶**上連續跑 AMEND
與 INVALIDATE。修掉「已失效不得再更正」之後它壞了 ——
**也就是說它原本依賴那個缺陷。**

改成每種 kind 用各自的記憶，並斷言各自映射到的狀態。

這件事我寫出來，因為「修 bug 導致既有測試壞掉」是一個訊號：那條測試在測的
不是它宣稱的東西。

## 4. 新測試（五條，各帶前置條件）

```
借用別的提案的 PASS receipt      含「被拒時 ACCEPTANCE_REQUESTED 沒增加」
apply 也擋借用                   換成另一份**也 PASS** 的 receipt
已失效不得再提案                 前置條件：第一次必須真的成功
並行競爭                         前置條件：B 必須在 A 生效前就問過
idempotency key 綁 target        原始碼斷言，且不得退回舊寫法
```

## 5. 收斂判定

```
第 1 輪  P1×2（subject 未綁、target 未檢查 effective）
根因     兩條各自獨立，但**都屬於「既有的保護沒有套到新路徑」**
         ——P1-1 是升格有、更正沒有；P1-2 是 store 的唯一性沒被用上
判定     收斂
```

## 6. 回歸

```
3a 164/164   3b 87/87   3c 508/508   upstream 5/5
三個 validator PASS   drift 9 files PASS
g6 32+6   verification_seam 10   promotion_to_record 15
promotion_repair_01 12   recall_bounded 36   mcp_tool_calls 16
correction 21
```

五個變異各自轉紅、還原後全綠。

> `surface_coverage` 本輪未重跑（它要 16 分鐘，而本輪沒有新增對外表面）。
> 若你要求重跑我就跑。

## 7. 仍未處理

1. **AMEND 的產品語意**我仍不確定（契約讓它與 SUPERSEDE 同狀態、只差不指名
   接替者）。
2. **`runtime.rb` 1200 行**、evaluator 588 行。重構卡已開。
3. **更正沒有真人驗收。**
4. 分詞、`relevance` 權重、CLI 六支欠債、`closeouts.interview` 的召回。

## 8. 請你回答

```
Q1  §2 的結構性保證（idempotency key 綁 target）有沒有繞過路徑？
Q2  §1 把解析移到 journal 之前，有沒有造成別的時序問題？
Q3  §3 那類「舊測試靠 bug 才過」的情形，還有哪幾條可能有同樣問題？
Q4  更正這條路還有哪一個 gate 是「升格有、更正沒有」？
```
