# G1 repair-01 — 定點 re-review 交付包

```
base       d9b1fc0
review_01  35439e1   （NO_GO，P1×4 ＋ P2×1，immutable）
repair_01  <本次>
```

定點 diff：`git diff 35439e1..HEAD`

## 1. 五個 finding 的共同根因

我只在 **Runtime 與 history** 改了 terminal 語意，**沒有一致套到 builder／
receipt／skip／CLI 輸出**。而且**驗收繞過了產品的真正出口** ——
所以四個 P1 一個都沒被抓到。

**內部 Hash 有資料不等於產品有出口。**

## 2. 逐條修正（全部走真正的 CLI 實測）

| | 修法 | CLI 實測 |
|---|---|---|
| **P1-1** builder 擋住正確關帳 | 新增 `confirmed_terminal?` 作為**單一判定**，`reduce_history` 改用它 | 第二次帶對答的 `review done` → `terminal: true`，exit 0 |
| **P1-2** receipt 誤報 terminal | `receipt_state` 改用同一判定；只有未確認時 `review_status` 回 `UNCONFIRMED`、`terminal_closeout: false`，另給 `unconfirmed_terminal_attempts` 計數 | `"review_status": "UNCONFIRMED"`、`"terminal_closeout": false` |
| **P1-3** skip 永遠關不掉 | `build_skip` 收 `interview:`，CLI skip 分支傳 `--interview` | 不帶 → `terminal: false`；帶 → `terminal: true`（SKIPPED terminal 行為保住） |
| **P1-4** 使用者看不到對答 | `review history` 印出問／答／決定者，並在有未確認時印警告 | `⚠ 有 1 次關帳沒有附對答內容，不算你確認過` ＋ `問 …／答 …` |
| **P2** 空內容算完整 | `Interview.problem` 逐項要求**非空字串** | `[""]`／`[nil]`／`["   "]`／`[123]` 全部不算確認 |

`confirmed_terminal?` 是**單一判定**：`reduce_history`、`receipt_state`、
`history` 三處共用，不留兩套語意（那正是本輪的根因）。

## 3. 驗收改走產品出口

新增 **11 條 CLI 層檢查**（真的 spawn `exe/omos-personal-memory`）：
install → 改 origin → `review done`（不帶／帶 interview）→ `review history`
→ `review receipt` → `review skip`（不帶／帶）→ 壞 JSON。

**上一版的 I1～I6 是直接組 payload 呼叫 Runtime**，所以 builder 與 CLI 輸出
的缺陷完全看不到。這一版的每一條都從 CLI 的 stdout 判定。

## 4. 反證（七個全部落在具名的 CLI 檢查上）

| | 變異 | 落在哪條檢查 |
|---|---|---|
| W1 | builder 不看確認狀態 | `CLI：先前未確認的 attempt 不得擋住帶對答的正確關帳` |
| W2 | receipt 不看確認狀態 | `CLI：receipt 不得把未確認說成 terminal（I6）` |
| W3 | skip 不收 interview | `CLI：帶 interview 的 review skip 算關掉` |
| W4 | history 不印對答 | `CLI：history 把對答的問與答印給使用者看` |
| W5 | history 不印未確認警告 | `CLI：history 警告使用者「沒有附對答內容…」` |
| W6 | 逐項非空字串不驗 | `I3 interview questions 空字串 → 不算確認` |
| W7 | 壞 JSON 當成沒給 | `CLI：壞掉的 interview JSON 明確報錯` |

### 4.1 採用你建議的三分類 oracle

```
有 FAIL 行                        → RED
SQLite3 Constraint／SQL 例外        → RED_BY_CONSTRAINT
沒有正常結束的總結行                 → INVALID（變異打到無關路徑，不算成功）
```

本輪七個全是 **RED**（具名檢查），沒有一個靠崩潰或 DB 約束。

## 5. 回歸

```text
3a  151/151 PASS｜總檢查 151   （上一版 137，本輪 +14）
3b  46/46   PASS｜總檢查 46
3c  487/487 PASS｜總檢查 487
git diff --check 乾淨
```

## 6. 要求

定點重審 §2～§4。B2 請在新基準再確認一次（你給的 `07ae42f`／3b 87/87／
3c 494/494 是在 `35439e1` 上的）。

G2～G6 不變。
