# Review 交付包｜提案真的變成記憶（Owner 裁決 2026-10-05「選 A」）

```
base       4b027b7
review     28efa88
commits    60230d3  查核（A5 ＋ A3）
           6aa40a3  確認與轉換（A6 ＋ A4）
           28efa88  使用入口（MCP 三支 ＋ CLI promote）
card       .work/CARD-PERSONAL-PROMOTION-TO-RECORD-20261005.md
reviewer   唯讀、對固定 commit；只有 P0／P1 阻擋
```

## 0. 這一卡之前與之後

```
之前   匯入 → Candidate(PROPOSED, verification_status=NOT_RUN) → **卡住**
       materialize_record 永遠 raise PMR_RECORD_MATERIALIZATION_UNAVAILABLE
       personal_acceptance_ref 全專案沒有任何一處寫入
       真人 2026-10-04 存的那筆 WAL 到昨天仍是提案，不是記憶

之後   Candidate → VerificationReceipt(PASS) → AcceptanceReceipt(ACCEPTED, USER)
       → PersonalMemoryRecord(ACTIVE)
```

## 1. Owner 裁決原文（驗收請對著這幾句看）

> 選 A。沿用每週回顧問答，不另開確認流程，也不要 Touch ID。
>
> AI 先完成查核、展示要採納的內容，再逐筆問我：「要把這筆正式收進你的記憶嗎？」
> 我明確同意後才能升格。
>
> 「開始回顧」「保存問答」「完成關帳」都不等於同意升格；沒回答或拒絕，
> 就保留為提案。
>
> 驗收必須證明同意後真的產生 Record，且能讀回內容與查核、確認紀錄，
> 不能只改狀態或顯示成功。

## 2. 契約改動（兩個 resource）

`VerificationReceipt` 與 `AcceptanceReceipt` 原本在
`contract_registry.reuse_existing` 裡被宣告，語意由 STD-00 凍結
（「immutable receipt」／「what checks actually ran」／「Authority decision」），
**但從來沒有欄位級定義**。本卡補的是這個——不是新增範圍。

**請重點審這一點**：`emem-promotion-gate.yaml#provenance_boundary` 明說它
無法確認 receipt 對應到真的發生過的事，因為「there is no receipt store in this
system to resolve it against, and building one is out of scope」。
本卡判斷那句「out of scope」是對那個 evaluator 說的，而本卡的 A3 要求 receipt
必須解析，所以 receipt store 就是本卡要補的東西，且用既有 `memory_rows` 的列
（不另建資料庫、不另建 writer）。**如果這個判斷不成立，請以 P1 退回。**

## 3. 三個關鍵設計（請逐一挑戰）

### 3.1 `verification_status` 是 checks 的函數，不是獨立欄位

`status_derivation_rule`：PASS 只在每一條 check 都 PASS 時成立。
發行端推導一次（`Runtime#verify_candidate!`），契約 evaluator 再**獨立**
比對一次（`validate_verification_receipt`）。

理由：通用的 `assert_required_paths` 只看欄位在不在，所以
「一條假的 PASS check ＋ `verification_status=PASS`」會通過所有欄位檢查——
那正是契約設這個 resource 要防的 nominal receipt。

### 3.2 插入邏輯從 public 收成 private

`write_row_unchecked` 是 public，而上面那條一致性是 prose 規則、
`ResourceEvaluator` 不會驗它。所以若讓 receipt 走 public 的 generic write，
任何呼叫端都能寫一張偽造 receipt。

做法：guard（`reject_caller_issued_receipt!`）留在 public 入口，
真正的插入移到 `private def insert_row!`，發行路徑直接呼叫它。

### 3.3 **不改 candidate 那一列**

這是最需要被挑戰的設計決定。

```
狀態只能走 PROPOSED → VERIFIED → ACCEPTANCE_REQUESTED → ACCEPTED_FOR_RECORD
（不能跳步），而列不可就地改寫（PMR_IN_PLACE_ROW_OVERWRITE）。
若改用「寫一列新 candidate 接在舊的後面」來前進狀態，
`validate_support_refs` 要求 support link 的 target_ref 等於被支撐那一列的 id
——於是每前進一步都要連帶複製整串 support link。
```

所以本卡的判斷是：append-only 的 store 裡，candidate 列上的
`candidate_status` 是**建立當時的事實**；「現在被接受了」由憑證鏈表達，
materializer 把結論記在 Record 的 `candidate_snapshot` 上。

SSP-298 的五步鏈（evidence → candidate → verification → acceptance → record）
**五個實體全部存在**，沒有跳步。但「candidate 列永遠顯示 PROPOSED」是否
違反 lifecycle 的意圖，**請獨立判斷**。

連帶後果已處理：`review_queue` 原本只看 `candidate_status == "PROPOSED"`，
所以升格後同一筆會每週被重複問、使用者同意過也沒用。改為從 Record 的
`origin_candidate_ref` 反查已升格者並排除（有測試）。

## 4. Owner 那三句話怎麼變成硬條件

| Owner 的話 | 程式層的實作 | 測試 |
|---|---|---|
| 明確同意才能升格 | `Acceptance.accepted?` 之外沒有任何路徑建立 Record；建立 Record 的呼叫點只有一個（原始碼斷言） | `test_agreeing_creates_a_record_row_in_sqlite_not_just_a_status`、`test_only_one_call_site_creates_a_record_row` |
| 逐筆問 | 問句**必須含該筆 candidate 的 ref**，否則拒絕 | `test_a_generic_question_cannot_stand_in_for_per_item_consent` |
| AI 不得代替同意 | `decided_by` 必須是 USER（純邏輯層與 evaluator 各擋一次）；MCP 的 `accept` schema **沒有這個欄位**，server 自己填 | `test_ai_cannot_consent_on_the_users_behalf`、`test_generic_write_still_cannot_create_an_acceptance_receipt` |
| 三件事都不等於同意 | 要求 receipt 自帶五件事（問了什麼／誰答／答了什麼／哪一筆／依據哪張查核憑證），湊不出來就產生不了 | `test_neither_starting_a_review_nor_saving_an_interview_nor_closing_out_creates_a_record` |
| 沒回答 → 保留提案 | 只問不答不產生任何 receipt | `test_not_answering_leaves_it_a_proposal_with_no_record` |
| 拒絕 → 保留提案 | 留 DECLINED 痕跡但不升格 | `test_declining_leaves_it_a_proposal_with_no_record_but_keeps_the_trace` |

**刻意不做自然語言判斷**：`consent` 必須帶明確的 `decision`，答案文字只作
稽核原話。若在那裡猜「嗯」「好像可以」算不算同意，就變成模型替使用者決定，
正是 Owner 要防的事。

## 5. 驗收方式（依 Owner「不能只改狀態或顯示成功」）

`test/promotion_to_record.rb` 的**正面斷言全部繞過產品 API，直接開 SQLite 讀**：

```ruby
def raw_rows(path, kind)
  db = SQLite3::Database.new(path, readonly: true)
  db.execute("SELECT resource_json FROM memory_rows WHERE kind = ?", [kind])
    .map { |r| JSON.parse(r[0]) }
end
```

產品自己的 read 路徑說「有了」不算證據——那就是「只顯示成功」。

讀得回來的四件事：Record 真的在表裡、內容讀得回、查核紀錄讀得回（含實際跑過
哪些 check 與各自解析了什麼）、確認紀錄讀得回（含使用者原話）。

## 6. 變異證明（測試真的承重）

十個變異各自讓對應測試轉紅、還原後全綠：

```
查核那一刀
  1 拿掉 generic write 的 receipt guard
  2 status 不再從 checks 推導，改信呼叫端
  3 evaluator 不再比對 status 與 checks 的一致性
  4 receipt_problem 不再檢查重放

確認那一刀
  5 decision 不是 ACCEPTED 也升格
  6 不再檢查 consent（AI 可代替同意）
  7 decided_by 不再要求 USER
  8 問句不再要求指名這一筆
  9 evaluator 不再擋 decided_by=AI
 10 回顧佇列不再排除已升格的
```

## 7. 回歸

```
3a 164/164   3b 87/87   3c 508/508   upstream 4/4
validate_personal_memory_runtime_contract   PASS
validate_packaged_governance_drift          PASS（9 files byte-identical）
g6_skill_registration   32 runs / 125 assertions
g6_review_entry          6 runs /  78 assertions
verification_seam       10 runs /  34 assertions
promotion_to_record     15 runs /  70 assertions
```

三條守門斷言（工具清單）正確地紅了，**明確更新期望值而非放寬成「至少包含」**，
逐一列舉保留，所以下一個偷加工具的人還是會被擋。3b 的 check-ID manifest
也抓到 check 名稱變更，一併更新。

## 8. 我自己知道的弱點（請據此加重審查）

1. **`freshness` 的值是我選的。** 契約要求該欄位存在但沒有列舉，我填「最後
   一次查核的時刻」。那是事實而非新詞彙，但**沒有上游依據**。
2. **`supersedes`／`superseded_by` 填空陣列。** 必填但新列沒有前身，nil 會被
   通用檢查當成缺。空陣列是我的判斷。
3. **`ownership_mode`／`visibility_scope` 原樣沿用 candidate**，所以 Record 會
   帶著 `EMPLOYEE_OWNED`／`EMPLOYEE_PRIVATE`——那是
   `CARD-VISIBILITY-FIELD-SEMANTICS-CLEANUP` 待 Owner 裁決的兩套詞彙問題。
   本卡刻意不順手改，否則新舊列會用兩套值。
4. **行數超標**：`runtime.rb` 762 行、`personal_memory_resource_evaluator.rb`
   423 行，都過了 400 的 Refactor 門檻。本卡未拆——拆 drift-gated 的 evaluator
   需要 aggregator ＋ 變異重證（既有教訓），應另開卡。
5. **尚未真人驗收**（卡上的 A10）。需要 Owner 在沙箱實際答「要」。
6. **尚未重打交付包**，`~/OMOS-Personal-Memory-a8ba07d.zip` 不含本卡。

## 9. 請 reviewer 回答的具體問題

```
Q1  §2 的判斷（receipt store 屬本卡範圍）成立嗎？
Q2  §3.3 的「不改 candidate 那一列」是否違反 lifecycle 的意圖？
    若違反，正確做法是什麼（含 support link 連鎖的代價）？
Q3  §8.1～8.3 三個我自選的值，有沒有上游依據被我漏掉？
Q4  Owner 那三句話還有哪一條能被繞過？請給出具體繞法，不是「建議加強」。
Q5  MCP 的 accept 不收 decided_by，但模型仍能偽造 answer 文字。
    除了「可稽核而非不可偽造」這個既有定位，還有別的收斂方式嗎？
```
