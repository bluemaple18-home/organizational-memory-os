# G1 L4 repair-01 — 定點 re-review 交付包

```
base       5608f94
review_01  dbca076   （NO_GO，P1×3，immutable）
repair_01  <本次>
```

定點 diff：`git diff dbca076..HEAD`

## 1. P1-1 治理原件漏提交 — 我的操作錯誤

我把 oracle 複製到 `scripts/lib/`，但 commit 時只 `git add` 了
`product/personal-memory`、`規格`、`.work/handoff` —— **原件沒有進 commit**。
工作區的未提交改動把 drift 遮住了，所以我自己跑的 drift gate 是綠的。

**本輪的提交用 `git add -A`，並當場驗證**：

```
scripts/lib/runtime_log_oracle.rb 與 governance/ 那份   逐位元組相同
規格/ 與 governance/規格/ 兩份                          逐位元組相同
scripts/validate_packaged_governance_drift.rb           PASS（9 files byte-identical）
```

## 2. P1-2 oracle 沒有反向約束 — 成立，而且我的反證也是假的

你指出「X5 只證明產品投影沒產生 transaction，沒有證明 oracle 會拒絕偽裝」。
**完全正確** —— 我拿掉 oracle 的反向 guard 時，產品仍然正確，所以沒有任何
檢查轉紅（本輪變異 Y2／Y4 當場再現）。

### 修法

| | |
|---|---|
| **反向約束** | `CLOSEOUT_REJECTED` **不得有 `transaction`** → `PMR_REJECTED_CLAIMS_TRANSACTION` |
| **專屬 path** | 新增契約的 `rejected_path`（只有 `RUNTIME_POLICY_CHECK`）。沿用 `write_path` 會宣稱走過 `RUNTIME_TRANSACTION`／`STORE_WRITE` 卻說沒有 transaction —— 你指出的語意矛盾 |
| **oracle 強制** | `expected_path` 對這個 kind 用 `rejected_path` |

### 驗收方式也改了（這是本輪的重點）

**偽造一份壞 log，斷言 oracle 會拒絕**，不是只驗產品不產生它：

```
拒絕事件宣稱 committed transaction        → PMR_REJECTED_CLAIMS_TRANSACTION
拒絕事件沿用 write_path                   → PMR_PATH_NOT_DECLARED_PATH
envelope 夾帶額外欄位                     → PMR_REJECTION_ENVELOPE_INVALID
envelope 缺 reason_code                  → PMR_REJECTION_ENVELOPE_INVALID
envelope 的 review_period_id 是空白       → PMR_REJECTION_ENVELOPE_INVALID
拒絕事件改記成 CLOSEOUT_COMMIT            → 被拒（payload mismatch）
未動過的真實 log                          → nil（對照組）
```

## 3. P1-3 未驗證的整份 closeout 落地 — 成立

interview 驗證在週期契約**之前**，所以只要 `review_period_id` 合法，任意欄位
（含敏感內容）都會隨著拒絕永久寫進 `payload_json`。

**改成最小 envelope**，照你的建議：

```json
{ "review_period_id": "urn:omos:personal-memory:review-period:2026-W38",
  "reason_code": "PMR_CLOSEOUT_INTERVIEW_REQUIRED" }
```

oracle 新增 `REJECTION_ALLOWED_FIELDS`，**欄位集合封閉**且兩欄都不得為空。
投影把它映到 `op["rejection"]`，**不再映到 `op["closeout"]`** ——
拒絕事件不得帶 closeout payload。

## 4. 反證（10 個全紅）

| | 變異 | 結果 |
|---|---|---|
| Y1 | 投影給拒絕事件加 committed transaction | RED |
| **Y2** | **oracle 不反向禁止 transaction** | **RED**（上一版是假綠） |
| Y3 | 把整份 closeout 存回 journal | RED |
| **Y4** | **oracle 不驗 envelope 欄位** | **RED**（上一版是假綠） |
| Y5 | 拒絕事件沿用 `write_path` | RED |
| Y6 | oracle 不要求 `rejected_path` | RED |
| Y7 | oracle 允許 `rejection` 混在 `CLOSEOUT_COMMIT` | RED |
| — | 前一輪的 X1／X3／X11（journal／提示／垃圾請求） | 仍 RED |

## 5. 回歸

```text
3a  163/163 PASS｜總檢查 163   （上一版 153，本輪 +10）
3b  46/46   PASS｜總檢查 46
3c  487/487 PASS｜總檢查 487
governance drift gate           PASS（9 files byte-identical）
git diff --check 乾淨
```

## 6. 你已確認成立、本輪未改動的部分

- 驗收 7 的四種垃圾請求都在 journal 前被擋
- `decided_by` 與 selected refs 對齊，CLI 逐項顯示
- `receipt.rejected_attempts` 是 content-free 計數
- `Fixtures.closeout` 帶完整 interview
- FAILED history 漂移漏洞真的消失（你用 `WRC_PROMOTION_IDENTITY_DRIFT` 驗過）

## 7. 要求

定點重審 §1～§3。**請從乾淨展開的 commit 驗 drift**（那是上一輪漏掉的）。

B2 請在新基準再確認一次 —— 本輪動了 `contract.rb`、`runtime.rb`、
oracle 與兩份 spec。

G2～G6 不變。
