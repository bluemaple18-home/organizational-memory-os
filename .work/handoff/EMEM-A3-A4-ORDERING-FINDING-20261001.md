# A3／A4 排序發現 — A3 現在無法做，須先決定 A5

```
status   待 Owner 裁決（未開始實作）
opened   2026-10-01
owner    A 線
```

## 1. 原本的計畫錯了

我宣告過「checkpoint-2 之後接 A3／A4」。查過現況之後，**A3 現在做不了**。

| 查到的事實 | 位置 |
|---|---|
| evaluator 對兩個 receipt **只做 `present?`** | `personal_memory_resource_evaluator.rb:227-228` |
| **沒有任何東西簽發 receipt**（verification 或 acceptance 都沒有） | `lib/`、`governance/scripts/lib/` 全域搜尋無結果 |
| 契約**只要求 `*_receipt_ref` 存在**，沒有定義 receipt 的形狀或簽發方式 | `ai-work-record-boundary.yaml:84-85` 只有 `receipts_required` 的對應 |
| A6（PersonalAcceptance）**BLOCKED**，等 E 方案裁決 | 4b 卡 |

A3 的工作是「receipt 解析＋subject/owner/tenant 綁定＋防重放」。
**沒有東西被簽發，就沒有東西可以解析。**

## 2. 一個讓事情變簡單的事實

**產品裡沒有任何地方建立 `PersonalMemoryRecord`。**

```
lib/ exe/ skills/ 全域搜尋：只有註解與錯誤訊息提到它
唯一真的建立 Record 的是測試，走 write_row_via
```

所以把 Record 建立改成 **fail closed**，**今天不會弄壞任何功能**。
Candidate（存入）照常，而升格（第 6 格）還沒開卡。

## 3. 兩個做法

### 選項 A｜只做 A4 fail-closed（最小）

Record 只能由 materializer 建立；materializer 要求兩個 receipt **解析得到**；
因為沒有簽發機制，**任何 Record 都建不出來**。

- **關掉 measured gap**：`conformance_3a:50` 證明的「偽造 receipt 被接受」直接消失
- **成本最低**，不需要定義 receipt 形狀，不碰契約
- **風險**：resolver 的**成功路徑永遠不會被執行到**。那正是我這幾輪反覆
  犯的錯——宣稱一個保護，但斷言從來沒看過它成功的樣子。
  下一輪 reviewer 很可能（也應該）以此擋下。

### 選項 B｜A5 ＋ A3 ＋ A4（建議）

先做 **A5：VerificationReceipt 簽發**（verification 是機械性的——
依測試／conformance 證據，不需要人），然後：

- A3 的 resolver 對 **verification 半邊有真實的成功路徑**可測（正例＋反例）
- acceptance 半邊仍然 fail closed，等 E 裁決
- Record 仍然建不出來（需要兩個都解析成功），但**機制在 verification 半邊
  被完整驗證過**

- **成本**：要定義 VerificationReceipt 的形狀。契約目前沒有定義，
  這是**新增契約內容**，屬 `PRODUCT_FIT_TRIGGER`，需要你核准範圍
- **效益**：A3 的保護有可觀測的成功路徑，不會重複這幾輪的錯

## 4. 我的建議

**選項 B。**

理由不是「比較完整」，是**選項 A 會讓我再交一次「宣稱有保護但沒觀測過」的
東西**。這幾輪的 NO_GO 根因都是這個（manifest fail-open、S4、S5、
journal），我不想再交一次同形狀的東西。

如果你要先關掉 measured gap 再說，選項 A 也是合理的——那就要明寫
「resolver 成功路徑未驗證」為已知缺口，並具名記在 conformance 裡，
像現在的 `【已知缺口 A3 未完成】` 那樣。

## 5. 不論選哪個，都要 Owner 先裁決

選項 B 要新增契約內容（VerificationReceipt 的形狀），那是
`PRODUCT_FIT_TRIGGER`。選項 A 要接受一個具名的已知缺口。
兩者都不該由我自己決定。
