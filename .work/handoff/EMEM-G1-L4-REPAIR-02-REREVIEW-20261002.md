# G1 L4 repair-02 — 定點 re-review 交付包

```
base       5608f94
review_01  dbca076   （NO_GO，immutable）
repair_01  ad417c9   （NO_GO，P1×1 ＋ P2×1，immutable）
repair_02  <本次>
```

定點 diff：`git diff ad417c9..HEAD`

## 1. P1 上游正式驗證鏈沒接上 — 成立，而且根因是我沒跑過那條鏈

我改了 `runtime_log_oracle`，卻沒接上
`validate_personal_memory_runtime_contract.rb`：

```
ERROR_CONTRACT         缺 PMR_REJECTED_CLAIMS_TRANSACTION／PMR_REJECTION_ENVELOPE_INVALID
REQUIRED_BINDING_KEYS  缺 rejected_path
validator              沒讀、沒驗 rejected_path
BINDINGS               沒傳 rejected_path
```

**產品 conformance 全綠，上游契約鏈卻是紅的 —— 而我連那條鏈都沒跑過。**
你跑了才發現。

### 1.1 修法

四處都補齊了，正式 validator 現在 `PASS（surfaces=2 hosts=2 codes=51）`。

### 1.2 ⚠️ 更重要的：把那條鏈納入 conformance

新增 **`test/conformance_upstream.rb`**（4 條）：

```
validate_personal_memory_runtime_contract.rb   必須 PASS
validate_packaged_governance_drift.rb          必須 PASS
原件與 package 的 runtime_log_oracle.rb        逐位元組相同
原件與 package 的 spec                         逐位元組相同
```

後兩條是因為「忘了 `git add` 原件」是**實際發生過的錯**（上一輪的 P1-1）——
drift gate 之外再直接比一次。

**為什麼獨立一個檔**：這些 validator 會開自己的 store，塞進 3a 的行程裡會跟
測試開著的連線互相干擾（實測會讓 3a 在重開連線時炸在
`PRAGMA journal_mode=WAL`）。我先試過放進 3a，確認會壞才拆出來。

> **下次改 oracle 或 spec 就不可能漏掉這條鏈。**

## 2. P2 `reason_code` 可被偽造 — 成立

原本只驗非空，所以改成 `NOT_AN_INTERVIEW_ERROR` 也過。
**留一個有語意但不驗值的欄位，等於讓拒絕的原因可以被亂寫。**

已鎖死：`reason_code` 必須**精確等於** `PMR_CLOSEOUT_INTERVIEW_REQUIRED`
（`REJECTION_REASON` 常數）。沒有刪掉這個欄位，因為它是稽核時「為什麼被拒」
的唯一來源。

## 3. 反證（5 個全紅）

| | 變異 | 結果 |
|---|---|---|
| U1 | `ERROR_CONTRACT` 缺新錯碼 | RED｜`validate_personal_memory_runtime_contract` |
| **U2** | **把 spec 的 `rejected_path` 改壞**（改成完整 write_path） | **RED**｜同上 |
| U3 | `REQUIRED_BINDING_KEYS` 缺 `rejected_path` | RED｜drift gate |
| U4 | 原件與 package 不同步（只改 package） | RED｜drift gate |
| U5 | `reason_code` 只驗非空 | RED｜`oracle 擋下：reason_code 被改成別的值` |

> U2 第一版我寫成「拿掉 validator 的檢查」—— 那是**空洞變異**，因為 spec
> 本來就是對的，看不出差別。正確的驗法是**改壞 spec**，看 validator 會不會
> 抓到。改了之後 RED。

## 4. 回歸（四支）

```text
3a        164/164 PASS｜總檢查 164
3b        46/46   PASS｜總檢查 46
3c        487/487 PASS｜總檢查 487
upstream  4/4     PASS｜總檢查 4        ← 新增
git diff --check 乾淨
```

> 跑 U2 的時候我的 `cd ..` 跑錯目錄，還原指令沒生效，spec 一度留在壞的狀態。
> 當場發現並還原，現在兩份逐位元組相同、四支全綠。

## 5. 你已確認、本輪未改動

- 乾淨 commit 的 drift：PASS（9 files byte-identical）
- transaction 反向約束與專屬 `rejected_path` 的方向
- 最小 envelope 不再保存原始 closeout
- 偽造 transaction／write path／額外欄位／缺欄位的 oracle 負例

## 6. 要求

定點重審 §1～§2。**請從乾淨展開的 commit 跑一次四支 ＋ 兩個上游 validator。**

B2 請在新基準再確認一次 —— 本輪動了 oracle、validator、兩份 spec，
並新增 `test/conformance_upstream.rb`。
