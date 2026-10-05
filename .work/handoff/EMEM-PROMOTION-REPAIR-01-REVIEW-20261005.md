# repair-01 複審交付包｜升格卡的五條 P1

```
base       28efa88（前一輪 review 的 commit）
review     22bfb93
card       .work/CARD-PERSONAL-PROMOTION-TO-RECORD-20261005.md
前一輪      .work/handoff/EMEM-PROMOTION-TO-RECORD-REVIEW-20261005.md（NO_GO）
輪次        第 1 輪 review → repair-01。**收斂中**（見 §4）
```

## 0. 結論

**五條 P1 全部修掉，而且我用你給的原始繞法逐條反驗過。**

沒有爭論任何一條 —— 我自己先獨立重現了五條才動手。

## 1. 逐條

| | 修法 | 反驗 |
|---|---|---|
| **P1-1** generic write 可偽造 AcceptanceReceipt | guard 真的接上 `write_row_unchecked` | `issued_by=CALLER_FORGED` → `PMR_ACCEPTANCE_RECEIPT_CALLER_ISSUED`，rows=0 |
| **P1-2** 可跳過「展示並問」 | `acceptance_question` 把正式問句記進 journal 的新 kind `ACCEPTANCE_REQUESTED`；`accept_candidate!` 必須對得上同一筆、同一張查核憑證、**逐字相同**的問句 | 自組問句 → `PMR_ACCEPTANCE_WITHOUT_RECORDED_REQUEST`；問句多一個字也被擋；正式流程仍可升格 |
| **P1-3** 正式載入鏈缺 `review_queue` | `runtime.rb` 補 `require_relative` | 另起一個**只** `require "omos/runtime"` 的子程序斷言 `ReviewQueue` 已被帶進來 |
| **P1-4a** 不冪等 | 重放既有 receipt，`issued_at` 保留第一次 | 隔 1.1 秒重查：不崩、列數 1、id 相同、`issued_at` 相同 |
| **P1-4b** 非原子 | `insert_row!` 拆成 `prepare_row!`（只判定）＋ `commit_prepared!`（一次交易） | 注入交易中第二個 INSERT 失敗 → `acceptance=0 record=0` |
| **P1-5** 沒解析 SourceAnchor | resolver 改收整個 link，要求 evidence 與 anchor 解析到**同一份** envelope 且 profile 相符 | 改掉 envelope 的 `anchor_ref` → FAIL；只改 `profile` → 也 FAIL |

## 2. P1-2 的誠實聲明（依你的 Q5）

我**沒有**把這條說成保護。契約裡新增了一條規則明寫：

> `request_is_not_proof_of_a_human_rule`: This closes the skip-the-step hole and
> nothing more. The request is recorded by the same runtime the model can call,
> so a model may request and then answer by itself; what the request proves is
> that the official question was put, not that a person answered it. Acceptance
> therefore remains an auditable USER-attributed claim rather than an unforgeable
> one, and this contract does not claim otherwise. Making it unforgeable needs a
> Host-native confirmation channel the model cannot write to; removing
> `decided_by` from a tool schema is not that channel.

**你那句「只把欄位從 MCP schema 拿掉沒有提供保護」我接受，並寫進契約。**

## 3. 兩條 P1 是同一個根因

**P1-1 與 P1-3 都是「我的測試沒走正式入口，所以綠燈是假的」。**

- P1-1：guard 有定義卻從未呼叫，而測試只打 `Contract.resource_problem`
- P1-3：`ReviewQueue` 依賴是**測試**先 require 的，遮住正式載入鏈會 NameError

這與 A1/A2 當年同一條教訓。所以 repair-01 的測試每一條都從 public API 或
generic write 進去；P1-3 那條更是另起子程序，只載入產品自己的入口。

## 4. 收斂判定

```
輪次    第 1 輪 review → repair-01
根因    五條分屬四個不同根因（假覆蓋 ×2、id／canonical 不一致、
        多次提交、resolver 只做一半），不是同一個換位置出現
判定    **收斂**
```

本輪沒有任何一條是「再抽一個 verify seam」或「再補一次 post-condition」
那種同形狀的修法，所以不觸發 hard stop。

## 5. 過程中兩個既有守門機制抓到我

這兩件事我覺得值得你知道，因為它們證明前幾輪立的守門是有效的：

1. **Record 寫入點的原始碼斷言**抓到我把 `insert_row!(kind: RECORD_KIND` 改成
   `prepare_row!`——我明確更新斷言並**加了一條** `refute_match` 確保 Record
   不得走單列落地路徑，沒有放寬。
2. **oracle 的 `REQUIRED_BINDING_KEYS`** 抓到我在 oracle 加了 `requested_path`
   卻忘了在產品的 `runtime_log_bindings` 傳——3a／3b 當場崩，不是靜默。

## 6. 回歸

```
3a 164/164   3b 87/87   3c 508/508   upstream 4/4
validate_personal_memory_runtime_contract   PASS
validate_packaged_governance_drift          PASS（9 files byte-identical）
g6_skill_registration   32 / 125
g6_review_entry          6 /  78
verification_seam       10 /  34
promotion_to_record     15 /  72
promotion_repair_01     12 /  36   ← 本輪新增
```

五個修法各自拆掉都轉紅、還原後全綠。CLI 正式入口實跑仍可升格。

## 7. 未處理（請確認這兩項延後可接受）

1. **你的 P2**：`inbox list` 仍把已升格者顯示為 `PROPOSED`。你建議建立單一
   「effective candidate state」投影供 inbox／review queue／read 共用。
   本輪只修了 `review_queue`（否則同一筆會每週被重問，那是功能性失效）。
   **投影要共用就會動到 inbox／cli／mcp 的讀出路徑，我認為該獨立一卡**，
   否則這張卡會繼續長大。
2. **`runtime.rb` 已 919 行**（前一輪 762）。遠超 400 的 Refactor 門檻。
   拆它需要 aggregator ＋ 變異重證，另卡。

## 8. 請你回答

```
Q1  五條的修法有沒有哪一條只是把繞法推到別的入口？
Q2  §2 的誠實聲明夠不夠，還是你認為「可稽核」本身就不該算交付？
Q3  P1-4b 的 prepare／commit 拆法有沒有破壞「判定在交易之外」的原始約束？
Q4  還有新的繞法嗎？請給具體路徑，不是「建議加強」。
```
