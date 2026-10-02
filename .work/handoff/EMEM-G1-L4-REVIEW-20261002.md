# G1 改採 L4（拒絕 ＋ journal 留痕）— 定點 review 交付包

```
base    5608f94
review  <本次>
裁決     Owner 2026-10-02：L4
```

定點 diff：`git diff 5608f94..HEAD`

## 0. 前提已確認（Owner 指定）

```
git log origin..HEAD        36 commits ahead ——**完全沒有 push**
真實家目錄                   無 ~/.omos ——**沒有安裝過**
家目錄的 ZIP                 f0814cec…（F1 那包，早於 G1）
```

**沒有任何已部署的「未確認 closeout 列」，可以安全撤回。**

## 1. 你的更正我接受：L4 不是零契約變更

`operation_journal` 的 `kind` 是封閉列舉。我原本說「用既有的 journal，不碰
契約」—— **那講得太滿**。

已依你核准做最小擴充：

| | 變更 |
|---|---|
| **oracle** | `OPERATION_KINDS` 加入 `CLOSEOUT_REJECTED`；**刻意不加進 `WRITE_KINDS`**（它什麼都沒落地，不得宣稱 committed transaction）；`expected_payload` 允許它帶 `closeout` |
| **投影** | `operation_log` 把它映到 `op["closeout"]`，且**不給** `transaction` |
| **spec** | 新增 `closeout_interview_accountability` 區塊：requirement／audit／**no_masquerade**／not_claimed 四條規則。repo 與 `governance/` 兩份**逐位元組相同** |

## 2. 撤掉與保留

**撤掉**（L4 下全部不需要）：

```
confirmed_terminal?                 撤除——terminal 恢復單一語意
interview_schema 蓋章                撤除——J3 不需要機制
未確認 terminal 的 history 過濾        撤除——順帶修掉我上一輪造成的
                                     「FAILED history 被丟棄 → promotion
                                      identity 漂移」那個新漏洞
is_terminal 的特殊條件               撤除
closeout 內的 unconfirmed 計數        撤除
```

**保留**：`Interview.problem`、CLI `--interview`、history 顯示成功關帳的問答。

## 3. L4 的形狀

```
authorize!                          垃圾請求在這裡就擋掉
→ closeout 是 Hash ＋ period_id 合法   連哪一週都認不出來的不往下走
→ **interview 檢查**                  缺／不完整 → 拒絕 ＋ 寫 CLOSEOUT_REJECTED
→ presence（可選，預設關閉）           明知會拒絕不跳提示
→ 契約驗證 ＋ 寫入
```

`decided_by` 的 key **必須與 `selected_item_refs` 完全對齊**（你的 P1）：
缺了選到的項目、或有範圍外的項目，都不算完整。

`review history` 的輸出改成**逐筆**：

```
  v 2026-W38  NO_PROMOTION  起 2026-09-18  attempts=1
      ⚠ 有 1 次關帳嘗試因為沒有附對答內容被拒
        問 這週真的決定了什麼？
        答 WAL 週三定了
      決定者：
        urn:omos:…:candidate:… → USER
```

## 4. 驗收 1～8（全部走真 CLI）

| | 條件 | 結果 |
|---|---|---|
| 1 | 三個入口（`review done`／`review skip`／Runtime＝MCP CloseoutTool）缺／壞 interview | 全部 `PMR_CLOSEOUT_INTERVIEW_REQUIRED` |
| 2 | 每次拒絕恰好 +1 筆 `CLOSEOUT_REJECTED` | 4 次拒絕 → +4 |
| 3 | `closeouts` 筆數與 terminal 數 | **完全不變** |
| 4 | outstanding 仍 MISSING ＋ history 顯示被拒次數 | 兩者都成立 |
| 5 | 隨後帶完整 interview 可正常 terminal closeout（`done` 與 `skip` 都驗） | exit 0、`terminal: true`；history 印出問答；receipt 帶出被拒次數 |
| 6 | oracle 接受新事件；不得用既有 kind 偽裝；不得宣稱 committed | 判定 `nil`；`transaction` 為 nil；kind 獨立 |
| 7 | 垃圾請求（非 Hash／無 period／空白 period／未授權 surface） | 四種都被拒，**錯碼都不是** `INTERVIEW_REQUIRED`，且 `CLOSEOUT_REJECTED` **不增加** |
| 8 | 見 §5 | 11 個變異全紅 |

**另外補了一條你沒列但你明訂的順序**：

```
interview 先於 presence：缺對答時不得跳出任何確認提示
```

## 5. 反證（11 個，三分類 oracle）

| | 變異 | 結果 |
|---|---|---|
| X1 | 停止寫拒絕 journal | RED｜驗收2 |
| X2 | 誤寫 closeout（不拒絕） | RED｜驗收1 |
| X3 | 拒絕後清提示 | RED｜驗收4 |
| X4 | **把拒絕偽裝成 `CLOSEOUT_COMMIT`** | RED｜驗收2 |
| X5 | 拒絕事件宣稱 committed transaction | RED｜驗收6 |
| X6 | oracle 不認新 kind | RED｜驗收6 |
| X7 | **presence 移到 interview 之前** | RED｜C1 |
| X8 | `decided_by` 不驗對齊 | RED｜interview 逐筆 |
| X9 | history CLI 不印被拒次數 | RED｜驗收4 |
| X10 | receipt 不帶被拒次數 | RED｜驗收5 |
| X11 | 垃圾請求也記成 interview 拒絕 | RED｜驗收7 |

三分類：`RED`（具名 FAIL）／`RED_BY_CONSTRAINT`（SQLite 例外）／
`INVALID`（崩潰，不算成功）。**11 個全是 RED。**

> X7 第一版是**無效變異**（我寫成 `nil || ...`，值完全一樣）。
> 已改成真的把 presence 搬到前面 → RED。

## 6. 兩個刻意的既有行為擴充，請確認

1. **receipt 的封閉欄位集合加了 `rejected_attempts`。** 那份清單只在
   `conformance_3c` 裡（沒有契約來源）。shape 仍封閉，而且仍 content-free
   —— 它是一個計數，不帶任何知識內容。
2. **`Support::Fixtures.closeout` 帶完整 interview。** 它代表「一次正常、
   已確認的關帳」；`decided_by` 與 `selected_item_refs` 對齊。
   3c 兩處 `build_done` 的 `decided_by` 改成從 due items 推出來，不寫死空的。

## 7. 回歸

```text
3a  153/153 PASS｜總檢查 153
3b  46/46   PASS｜總檢查 46
3c  487/487 PASS｜總檢查 487
git diff --check 乾淨
真實家目錄：無 ~/.omos
```

> 過程中我的探針忘了帶 `HOME`，在真實家目錄建出一個空 store
> （三個表皆 0 筆）。已確認無資料後清除，家目錄回到原狀。

## 8. 仍未完成（不當成完成）

| | |
|---|---|
| G2 | 排程不能啟動對話 |
| G3 | `0 筆待處理` 時也會提示 |
| G4 | 真正的「續接」未實作 |
| G5 | 沒有欠期時不提示，但沒有輸出說明原因 |
| G6 | 「hook 產出提示 → AI 真的開口」這段未被觀測 |

**G1 本身**：對答內容**可以被偽造**，這是設計上接受的。
不宣稱已解決「AI 不問就關帳」，只宣稱 **偷關帳不可能靜默，而且看得見**。

## 9. 要求

就 §1～§6 給 GO 或 NO_GO，重點在 §4 驗收 7（垃圾請求不得被冒稱）、
§5 的 X4／X5（偽裝）與 §6 的兩個既有行為擴充。
