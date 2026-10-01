# A 線 A1／A2 repair-02 — 定點 re-review 交付包

## 鎖定

```
base              e85b0fb   控制基準
original_review   00e331e   A1/A2 第 1 版（NO_GO P1×2，immutable）
repair_01         70c155a   第 1 輪修復（NO_GO P1×2，immutable）
repair_02         ea09f5c   本次修復
branch            cc/emem-a-write-authority
worktree          /Users/matt/Documents/ChatGPT/知識庫-emem-a
```

定點 diff：`git diff 70c155a..ea09f5c`

`traces_to`：一次 batch confirmation，但底層 Candidate acceptance 可追溯。

## 0. 收斂狀態

第 2 輪 repair，**但換了修法形狀**。

P1-1 前兩版都是「把掃描器寫得更聰明」：

```
整檔豁免          → 被 runtime.rb 內的第二個 public method 繞過
逐行追 def        → 被 define_method 繞過
```

同一個形狀第三次就會被下一個語法形式再繞一次。你指的方向是對的——
**停止維護簡化版 Ruby parser，改用 Ruby 自己的 parser。**

## 1. P1-1 — define_method 繞過

**你的 finding 成立。** 改用 **Ripper AST**。

從 sexp 走下去追蹤「目前在哪個 method 裡」，`def`／`defs`／
`define_method`／`define_singleton_method` 走**同一條判定**，不再用正規式。

```ruby
allowed_callers = {
  "omos/runtime.rb"      => %w[write_row write_row_via],
  "omos/materializer.rb" => :any
}
```

**三種變異全部 RED**：

| | 變異 | 結果 |
|---|---|---|
| M1 | `def convenient_record_write` | RED `omos/runtime.rb:112（convenient_record_write → write_row_unchecked）` |
| M2 | `define_method(:convenient_record_write)`（**你的手法**） | RED，同樣指出 method 名 |
| M3 | `define_singleton_method(:sneaky_write)` → `write_row_via` | RED |

## 2. P1-2 — 總檢查數只是列印值

**你的 finding 成立。** 建立 **check ID manifest**，照你列的四條做：

```
test/manifest/3a.txt   33 項
test/manifest/3b.txt   46 項
test/manifest/3c.txt  485 項
```

`report!` 強制比對：

- **ID 重複** → FAIL
- **少了 manifest 裡的** → FAIL（環境分支必須登記 N/A，不得直接跳過）
- **多了 manifest 沒有的** → FAIL（新增檢查要刻意更新 manifest）
- 產生 manifest 必須明確 `OMOS_DUMP_MANIFEST=1`，**不會自動接受**

`quarantine` 群組原本整段 `next`，改成逐條登記 N/A（`QUARANTINE_CHECKS` 七項）。

**反證**：

| | 變異 | 結果 |
|---|---|---|
| N1 | 偷偷少一條 check | RED `484/485` |
| N2 | 整段 `next`（**你的原始手法**） | RED `478/479` |
| N3 | 偷加一條沒進 manifest 的 | RED `486/487` |

模擬非 Darwin：

```
3c conformance：478/478 PASS｜總檢查 485（7 項本環境無法驗證，見上方 N/A）
```

**總數不掉。** 這就是你要的不變量。

### 2.1 manifest 一上線就抓到兩個既有問題

這兩個不在我的 diff 裡，是 manifest 建立時才暴露的：

```
§1.4 install↔remove 真併發不得因過期快照炸出例外   ← 在 8.times 迴圈裡重複 8 次
P1 錯誤訊息要說得出是「回報成功但未收斂」            ← bootstrap 與 bootout 兩條同名
```

重複的 check 名稱會讓 manifest 無法逐項比對，也讓報表上看不出是哪一輪壞的。
已改成唯一名稱（`（第 N 輪）`／`bootstrap`／`bootout`）。

## 3. P2 — permissive defaults 的回歸鎖

照你的建議補上：

```
record_body 省略 receipt keyword 必須 ArgumentError（不得有 permissive 預設）
```

反證：把 `verification_receipt:` / `acceptance_receipt:` 的預設值加回去 → **RED**。

## 4. 回歸

```text
3a  33/33 PASS｜總檢查 33
3b  46/46 PASS｜總檢查 46
3c  485/485 PASS｜總檢查 485          （有 codex）
3c  482/482 PASS｜總檢查 485，N/A×3   （無 codex）
3c  478/478 PASS｜總檢查 485，N/A×7   （模擬非 Darwin）
git diff --check 乾淨
```

**3a 的演進**：26/26（原始，含偽造正例）→ 30/30 → 32/32 → 33/33。
**四輪都在增加，沒有一輪下降。**

## 5. 仍未完成

- **A3 之前 Record 仍可被偽造。** 已具名為 `【已知缺口 A3 未完成】`，
  並附事實斷言（evaluator 對 receipt 恰有 4 處 `present?`）。A3 落地後要翻面。
- **checkpoint-1 仍未到達** —— `support.rb` 這兩輪都改了簽名
  （repair-01 改成必填 keyword，repair-02 沒再動但 manifest 檔是新的）。
  B 線整合前要重新對基準。
- 本輪**沒有**碰 `contract.rb`、`規格/`、或任何 B 線檔案。

## 6. 要求

就 §1～§3 給 GO 或 NO_GO。每條 P0/P1 附可重現的變異。

若仍 NO_GO，請特別說明**是不是又是同一個修法形狀**——
P1-1 已經換過一次形狀（正規式 → 真 parser），若第三次仍被繞過，
那表示「原始碼層掃描」這個方向本身有問題，應該改成執行期的機制或
重新設計 Record 的建立路徑，而不是再修掃描器。
