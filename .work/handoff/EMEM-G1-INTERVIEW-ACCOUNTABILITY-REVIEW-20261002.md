# G1 關帳要帶對答內容 — 定點 review 交付包

```
base    d9b1fc0
review  <本次>
card    CARD-CLOSEOUT-INTERVIEW-ACCOUNTABILITY-20261002（Owner 已裁決 J1／J2／J3）
```

定點 diff：`git diff d9b1fc0..HEAD`

## 0. 定位（不宣稱防護）

**這不是防護，是可稽核。** AI 可以編一段假的對答填進來 ——
軟體層做不到不可偽造（AI 與使用者共用同一個 shell）。

它做到的是：**使用者是唯一看得出「那不是我說的」的人**，
而對答內容會攤在他眼前；而且 **AI 偷關帳不會讓提示消失**，所以偷關沒有好處。

## 1. Owner 裁決的三條，逐條落地

| | 裁決 | 實作 |
|---|---|---|
| **J1** | 照實保存但不清提示 | 沒有／不完整 interview 的關帳**照實落地**（`attempts` 算得到、payload 原樣存），但 `status` 不算關掉、提示不清 |
| **J2** | interview 對保存**非必填**，但完整 interview 是「標記已確認 ＋ 清提示」的**必要條件** | `build_done(..., interview:)` 選填；`Interview.confirmed?` 要求 questions／answers 非空且數量一致、`decided_by` 的值只能 USER／AI |
| **J3** | **不回溯**，只對新 closeout 生效 | 產品在寫入時蓋 `interview_schema: 1`。**沒有這個章 → 舊資料 → 算已確認**。Lettie／Wen 升級後不會突然看到一堆未補 |

**產品蓋章是必要的**：呼叫端自己填的 `interview_schema` 會被**覆寫**，
否則 AI 只要省略這個鍵就能假裝自己是 J3 的舊資料。

## 2. ⚠️ 一個 J1 與 J2 的矛盾，我修了，請確認

照字面實作會出事：

```
AI 送一筆沒有 interview 的關帳 → 照實存了（J1）、但不算關掉（J2）
使用者之後想正確關帳            → WRC_DUPLICATE_TERMINAL_CLOSEOUT 拒絕
結果                            → AI 的爛關帳永久堵住使用者的正確關帳
```

**那比原來的問題更糟。** 所以：**未確認的 attempt 不佔 terminal 名額。**

對契約來說它不是 terminal closeout —— 它確實沒有把週期關掉。
payload 原樣存著（J1），只有衍生的 `is_terminal` 反映「這一筆沒關掉這週」。

**請確認這個推論符合裁決意圖。** 如果不符，J1 與 J2 需要再裁決一次。

## 3. 實測（沙箱）

```
I2 不帶 interview        status=MISSING       attempts=1 未確認=1 仍提示=true
I1 完整 interview 跟上    status=NO_PROMOTION  attempts=2 未確認=1 仍提示=false
J3 舊資料（無章）         status=NO_PROMOTION  未確認=0   仍提示=false
is_terminal 旗標         [[1, 0], [2, 1]]
```

**未確認那筆在第二筆成功之後仍然看得見**（`未確認=1`）—— 那是可稽核的重點。

## 4. 反證

| | 變異 | 結果 |
|---|---|---|
| V1 | 沒有 interview 也算確認 | RED｜`I2 … 仍然提示（J1）` |
| V2 | 不驗 questions／answers 數量一致 | RED｜`I3 數量不一致` |
| V3 | `decided_by` 什麼值都收 | RED｜`I3 decided_by 值不合法` |
| V4 | 產品不蓋章（可假裝舊資料） | RED｜`I2 …（J1）` |
| V5 | 未確認也清提示 | RED｜`I2 …（J1）` |
| V6 | 未確認佔住 terminal 名額 | RED｜`未確認的 attempt 不佔 terminal 名額` |
| V7 | J3 回溯（舊資料變未確認） | RED｜`J3 不回溯` |
| V8 | history 不列 interview | RED｜`I4 … 列出 interview` |
| V9 | `is_terminal` 不看確認狀態 | **RED，但是被 SQLite 的約束擋下**（同一 period 只能一筆 terminal），不是被斷言抓到 |

### 4.1 我的變異工具原本把崩潰誤判成綠，已修

第一次跑的時候 V1／V4／V5／V6／V8 **全部報「綠」** —— 其實是測試**崩潰**，
而報表是最後才印的，所以一條 FAIL 都沒印出來，我的 `grep '^FAIL'` 就讀成綠。

**那跟這整輪被擋下的錯誤同一類：oracle 沒有觀測它宣稱的東西。**

兩處修正：

1. 變異工具改成「有 FAIL 行**或**沒有正常結束的總結行」都算 RED
2. 把崩潰點改成 nil-safe／包起來，讓變異**落在具名的檢查上** ——
   崩潰只證明「有東西變了」，不證明「宣稱抓這件事的那條斷言抓到了」

V9 仍然是崩潰，但原因不同：它撞到 **SQLite 的 unique terminal 約束**。
那是資料庫層的保護，比斷言更硬，我如實記錄而不假裝是斷言抓到的。

## 5. 新的使用者介面

```
omos-personal-memory review done --period 2026-W40 --interview interview.json
```

`--interview` **選填**（J2）。檔案是 JSON：

```json
{ "questions": ["…"], "answers": ["…"], "decided_by": { "<candidate-urn>": "USER" } }
```

壞掉的 JSON **直接報錯**（`REVIEW_INTERVIEW_NOT_JSON`），不當成「沒給」——
那會讓一次失敗的嘗試看起來像刻意不帶對答。

## 6. 波及面

`Support::Fixtures.closeout` 加了完整 interview —— 它代表「一次正常、已確認的
關帳」，所以驗 terminal 唯一性之類的既有測試要用已確認的關帳當基準。
「沒有／不完整」的案例在 I2／I3 單獨驗。

3c 兩處 `build_done` 補了 `interview:`（它們驗的是「週期都完成就不提回顧」與
「history 攤得出 surface」，需要已確認的關帳）。

## 7. 回歸

```text
3a  137/137 PASS｜總檢查 137   （base 118，本輪 +19）
3b  46/46   PASS｜總檢查 46
3c  487/487 PASS｜總檢查 487
git diff --check 乾淨
```

## 8. 仍未完成

| | |
|---|---|
| G2 | 排程不能啟動對話 |
| G3 | `0 筆待處理` 時也會提示 |
| G4 | 真正的「續接」未實作 |
| G5 | 沒有欠期時不提示，但沒有輸出說明原因 |
| G6 | 「hook 產出提示 → AI 真的開口」這段未被觀測 |

**G1 本身**：對答內容可以被偽造，這是設計上接受的（§0）。
不宣稱已解決「AI 不問就關帳」，只宣稱「偷關沒有好處、而且看得見」。

## 9. 要求

就 §1～§4 給 GO 或 NO_GO，**重點在 §2**（J1／J2 矛盾的修法是否符合裁決意圖）
與 **§4.1**（變異工具的 oracle 修正是否足夠）。

R5 的卡已依裁決改為 `CLOSED（K1）`，並記下 Owner 對我 K2 錯誤描述的更正。
