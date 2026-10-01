# A 線 A1／A2 — 定點 review 交付包

## 鎖定

```
base       e85b0fb   控制基準（rev-2 ＋ traces preflight）
review     00e331e   A1/A2
branch     cc/emem-a-write-authority
worktree   /Users/matt/Documents/ChatGPT/知識庫-emem-a
```

定點 diff：`git diff e85b0fb..00e331e`

`traces_to`：一次 batch confirmation，但底層 Candidate acceptance 可追溯；
Promotion 無法跳過 writer。

## 1. 這一輪做了什麼

**封死 generic write 建立 `PersonalMemoryRecord`。**

```ruby
write_row(kind: "PersonalMemoryRecord", …)
  → PMR_RECORD_REQUIRES_MATERIALIZER

write_row_via(via: MATERIALIZER_VIA, kind: "PersonalMemoryRecord", …)
  → 合法，給 materializer 用
```

兩個入口共用 `write_row_unchecked`（原本的實作）。

## 2. 交付方自己要先說清楚的三件事

### 2.1 `via:` 不是安全機制

呼叫端當然可以自己填 `via: MATERIALIZER_VIA`。**它擋不住任何有意繞過的人。**

它的作用只有一個：讓「誰在寫 Record」在原始碼層看得見，再由
`conformance_3a` 的結構斷言釘住「除了 `runtime.rb` 自己的定義與
`materializer.rb`，產品碼不得有第三個呼叫點」。

真正的保護是 **A3（receipt 必須解析、綁定、防重放）與 A4（materializer 是
唯一合法路徑）**。本輪只是止血，**不得宣稱 Record 已經不可偽造**。

### 2.2 A2 沒做完，checkpoint-1 尚未到達

計畫寫的是「改掉偽造範本：`support.rb` 的 `record_body` **與**
`conformance_3a:50`」。本輪**只改了 `conformance_3a`**。

`test/support.rb` 的 `record_body` 仍然填：

```ruby
verification_receipt_ref: "urn:omos:verification-receipt:vr-001"
personal_acceptance_ref:  "urn:omos:personal-acceptance:pa-001"
```

那兩個 ref 全 repo 只存在於該檔。現在它只能經 materializer 入口使用，暫時無害；
但 **A3 落地時一定要改**（屆時 receipt 要解析得到）。

> **checkpoint-1 尚未到達。B 線還不能動 `support.rb`。**

### 2.3 九處負例改道，請確認鑑別力沒掉

`conformance_3a` 原本有九處用 `write_row` 建 Record，其中多處是在測**別的**
規則（無 support link、未驗證、row id 形狀、CLI 宣稱 binding、idempotency、
rollback）。直接封會讓它們全部塌成 `PMR_RECORD_REQUIRES_MATERIALIZER`
一個錯碼，**失去鑑別力**。

所以那九處改走 `write_row_via`。**請確認這個改法沒有把原本的覆蓋稀釋掉。**

## 3. 測試覆蓋：26/26 → 30/30（不是下降）

| | 項目 |
|---|---|
| **retired** | 「寫入後以 SELECT 從實際資料表讀回」——原本的偽造正例 |
| **added** | ① generic write 建 Record → `PMR_RECORD_REQUIRES_MATERIALIZER`<br>② `via` 不對 → `PMR_RECORD_WRITE_VIA_INVALID`<br>③ 產品碼無第三個 Record 寫入點（原始碼層斷言）<br>④ 錯碼不得被改掉<br>⑤ 經 materializer 入口寫入後以 SELECT 讀回（取代退休的那條） |
| **新 baseline** | `3a 30/30` |
| **覆蓋未下降的證據** | 退休的那條語意是「Record 寫得進去」，由 added ⑤ 承接；另外四條是淨增。九處改道的負例錯碼全部維持原樣（見 §2.3） |

回歸：`3a 30/30`、`3b 46/46`、`3c 484/484`。

## 4. 要求 reviewer 看的

1. **§2.3 的改道有沒有稀釋覆蓋** —— 這是本輪最可能出錯的地方。
2. **§2.1 的措辭是否足夠誠實** —— `via:` 不是保護，交付包與原始碼註解都要講清楚，
   不得讓後面的人以為 Record 已經不可偽造。
3. **A3 之前這個中間狀態可不可接受** —— 現在 Record 寫得進去（經 via），
   而 receipt 仍然只做 `present?`。止血完成但缺口未閉合。
4. 本輪**沒有**碰 `contract.rb`、`規格/`、或任何 B 線檔案。

## 5. 下一步

照 GPT 裁定的順序，A 線接著是 **A-seam**（B1 的授權讀取 seam），
因為 **B 線的 B1 正卡在那裡**。A5／A6 排在其後。
