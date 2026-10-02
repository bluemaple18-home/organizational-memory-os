# 每週回顧流程 repair-02 — 定點 re-review 交付包

```
base       a3dc071
review_01  d193912   （NO_GO，immutable）
repair_01  e2d6c1f   （P1-1／P1-2／P1-3 已 GO；原 P2 仍 fail-open）
repair_02  <本次>
```

定點 diff：`git diff e2d6c1f..HEAD`（1 檔：`test/conformance_3a.rb`）

## 1. 這是同一個形狀第三次被繞過，所以我換了形狀

```
第 1 版  正規式只抓 ==                → 被 eql?／casecmp／case-when 繞過
第 2 版  Ripper ＋ COMPARE_OPS 清單    → 被 =~ 繞過（你這一輪）
```

**根因不是漏了 `=~`，是「運算子清單永遠列不完」。**
依 hard-stop 規則我沒有加第五個運算子。

## 2. 改成反向判定

**不列「禁止哪些比較」，改列「identity 欄位只允許出現在什麼地方」：**

```
identity 欄位的字面值，只能出現在「讀 identity[...]」這種形狀裡，
而且包著它的那個 method 裡只准有：
  · 結構性節點（def／hash／assoc／string／aref／args／call／period…）
  · 被呼叫的名字只有 `identity`（method 自己的宣告名不算）
  · `@kw` 只准是 `self`
```

**任何比較都會引入下列其中之一，因此一律轉紅：**

| 繞過形式 | 被什麼擋下 |
|---|---|
| `==`、`=~`、`<=>` | `:binary` 不在允許型別 |
| `.eql?`、`.match?`、`.casecmp`、`.start_with?` | 方法名不在 `ALLOWED_CALLS` |
| `case … when` | `:case`／`:when` 不在允許型別 |
| `? :` | `:ifop` 不在允許型別（**而且它不是方法呼叫**，前一版的名字清單抓不到） |
| `if … ` 修飾子 | `:if_mod` 不在允許型別 |

**以後 Ruby 新增的比較語法也會被擋**，因為它一定不在允許清單裡 ——
這是這次換形狀的重點。

## 3. 反證

**八種繞過全部 RED**（含你的 `=~`，與不是方法呼叫的 `?:`）：

```
RED  identity["tenant_id"] =~ /\\At-/ if false      ← 你的變異
RED  identity["tenant_id"] == "x"
RED  identity["tenant_id"].eql?("x")
RED  identity["tenant_id"].match?(/x/)
RED  identity["tenant_id"] ? 1 : 2
RED  identity["tenant_id"].start_with?("t-")
RED  identity["tenant_id"].casecmp("x")
RED  case identity["tenant_id"] when "x" then 1 else 2 end
```

**合法傳遞仍綠**（B2 需要的形狀）：

```
GREEN  { owner_ref: identity["employee_owner_ref"], tenant_id: identity["tenant_id"] }
```

> 中途我自己踩到一個：第一版把 **method 自己的宣告名**也算成「被呼叫的名字」，
> 於是合法傳遞也轉紅。已排除 `def` 的名字節點。
> 另外 `@kw` 不能無條件放行（`if`／`case` 也是 keyword token），
> 只放值為 `self` 的那個。

## 4. 回歸

```text
3a  119/119 PASS｜總檢查 119
3b  46/46   PASS｜總檢查 46
3c  487/487 PASS｜總檢查 487
git diff --check 乾淨
```

檢查總數不變（119）——換掉的是同一條斷言的判定方式，不是新增檢查。

## 5. 要求

定點重審 §2 的反向判定。**請試你想得到的第九種形式** ——
如果反向判定也被繞過，那表示「原始碼層斷言」這個方向本身有問題，
該改成執行期機制（但那會需要新的 authority，屬 `PRODUCT_FIT_TRIGGER`）。

B2 已在 `e2d6c1f` 確認相容（你給的 `4e69e49`／3b 87/87／3c 494/494），
本輪只改 `conformance_3a.rb` 的一條斷言，請在這個基準上再確認一次。

## 6. 仍未完成

G1～G6 不變（見 repair-01 §6）。
**J1／J2／J3 尚未裁決** —— `CARD-CLOSEOUT-INTERVIEW-ACCOUNTABILITY-20261002`
仍停在「待 Owner／GPT 裁決」，G1 要等它才能動工。
