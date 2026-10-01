# Record materialization fail closed — 定點 review 交付包

## 鎖定

```
base       cf32056   bounded projection repair-01（已 GO，checkpoint-2）
finding    5033b1a   A3/A4 排序發現
review     <本次>
worktree   /Users/matt/Documents/ChatGPT/知識庫-emem-a
裁決        Owner 2026-10-01：選項 A ＋形狀修正
```

定點 diff：`git diff 5033b1a..HEAD`

## 1. Owner 裁決與我照做的形狀

> 本輪不建立永遠失敗的 receipt resolver，也不宣稱 A3 完成；只在 Record
> materialization 入口明確 fail closed，所有 PersonalMemoryRecord 建立一律回
> `PMR_RECORD_MATERIALIZATION_UNAVAILABLE`。Candidate 與 B 線不受影響。
> 請把 receipt resolver 未實作列為 DEFERRED 事實，不要列成「成功路徑未驗證」
> 的既有保護。

照做的四件事：

1. **移除**原本的 `write_row_via` ＋ `MATERIALIZER_VIA`。那是一個
   **沒有 consumer 的 seam** —— 它讓 Record 寫得進去，而 receipt 只被
   `present?` 檢查，等於任何呼叫端都能自己宣告「已驗證、已接受」。
2. 新增 `Runtime#materialize_record` 作為單一入口，**一律** raise
   `PMR_RECORD_MATERIALIZATION_UNAVAILABLE`。
3. `write_row` 對 Record 走**同一個答案** —— 不區分「入口用錯」與「功能不
   存在」，因為區分會暗示其中一條路走得通。舊錯碼
   `PMR_RECORD_REQUIRES_MATERIALIZER` 已完全移除（有斷言確認不留兩套語彙）。
4. receipt resolver 未實作寫成 **DEFERRED D6 的事實**，不是既有保護。

## 2. 為什麼可以直接關掉

**產品裡沒有任何地方建立 Record。** `lib/`／`exe/`／`skills/` 全域搜尋只有
註解與錯誤訊息提到 `PersonalMemoryRecord`，唯一真的建立的是測試。

所以 fail closed **不會弄壞任何現有功能**：Candidate（存入）照常，
B 線不受影響，升格（第 6 格）還沒開卡。

## 3. 測試載具換掉了，請重點看這段

原本 3a 有十幾處拿 `write_row_via` 寫 Record 當**載具**來測別的東西。
Record 現在整個寫不進去，用它當載具只會測到那個閘門。分兩類處理：

| 原本測的 | 改法 |
|---|---|
| evaluator 對 **Record 本體**的判斷（無 support link、未驗證） | 直接呼叫 `Contract.resource_problem`，不經寫入路徑。**A4 落地後這些規則才會再被寫入路徑用到，覆蓋不能先掉** |
| write 自己的守衛（row id 模板、CLI 宣稱 binding、遠端 surface、idempotency、supersedes、trigger、重開連線） | 換用 `MemorySupportLink`。那些邏輯**與 kind 無關** |

**請判斷**：evaluator 的 Record 規則改成直接呼叫，是否算覆蓋等價？
我的理由是那些規則本來就是 evaluator 的職責，寫入路徑只是呼叫它。

## 4. 【已知缺口】那條的措辭改了

原本：`【已知缺口 A3 未完成】偽造 receipt 目前仍被接受`

現在拆成兩條，講清楚因果：

```
偽造 receipt 走不通，原因是 Record 建立不可用（不是 receipt 被解析）
【DEFERRED D6：receipt resolver 未實作】evaluator 對 receipt 仍只做 present? 不解析
```

**偽造走不通的原因是「Record 整個建不出來」，不是「receipt 驗過了」。**
evaluator 第 227／228／247／248 行仍然只做 `present?`。這個事實保留在
conformance 裡，A5＋A3＋A4 落地時要換成真正的解析正例與反例。

## 5. 反證

| | 變異 | 結果 |
|---|---|---|
| N1 | `write_row` 放行 Record | RED |
| N2 | `materialize_record` 改成真的寫進去 | RED |
| N3 | 把舊 seam（`write_row_via`）加回來 | RED |
| N4 | 把錯碼的值改掉 | RED |

**N4 第一版是假綠** —— 我的檢查都引用 `RECORD_UNAVAILABLE` 常數，所以把
常數的值改掉時所有檢查跟著移動而不轉紅。錯碼是**對外契約**（Host 與使用者
看到的是那個字串），已補上釘字面值的檢查。

## 6. 回歸

```text
3a  57/57 PASS｜總檢查 57
3b  46/46 PASS｜總檢查 46
3c  485/485 PASS｜總檢查 485
git diff --check 乾淨
```

## 7. 仍未完成（DEFERRED，不是遺漏）

A5（VerificationReceipt 簽發）、A3（resolver）、A4（materializer）一起開卡的
觸發條件是**兩個都成立**：

- A6／E 方案定案
- receipt issuance 有真實 consumer

不得只因為「想讓 Record 能建立」就先做半套 —— 那會重新打開偽造路徑。

## 8. 要求

就 §1～§5 給 GO 或 NO_GO，重點在 §3（測試載具換掉是否覆蓋等價）與
§4（措辭是否如實）。
