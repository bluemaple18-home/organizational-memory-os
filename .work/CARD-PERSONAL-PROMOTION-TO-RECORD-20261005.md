---
id: PERSONAL-PROMOTION-TO-RECORD-20261005
status: OWNER_SIGNED
type: implementation
lane: A
mainline: CC
owner_ruling: 2026-10-05「選 A」
traces: A3／A4／A5／A6（EMEM-REMEDIATION-TWO-LINE-SPLIT §2.3）、SSP-289
---

# 讓提案真的變成記憶（Owner 裁決：A）

## Owner 裁決原文（2026-10-05）

> 選 A。沿用每週回顧問答，不另開確認流程，也不要 Touch ID。
>
> AI 先完成查核、展示要採納的內容，再逐筆問我：「要把這筆正式收進你的記憶嗎？」
> 我明確同意後才能升格。
>
> 「開始回顧」「保存問答」「完成關帳」都不等於同意升格；沒回答或拒絕，
> 就保留為提案。
>
> 請按這個範圍開工。驗收必須證明同意後真的產生 Record，且能讀回內容與
> 查核、確認紀錄，不能只改狀態或顯示成功。

## 現況（為什麼這張是最核心的）

```
匯入 → PersonalMemoryCandidate(PROPOSED, verification_status=NOT_RUN)
     → **卡住**
materialize_record 永遠 raise PMR_RECORD_MATERIALIZATION_UNAVAILABLE
personal_acceptance_ref 全專案沒有任何一處寫入
```

真人 2026-10-04 存進去的那筆 WAL，到今天仍是**提案**，不是記憶。

## 線別與所有權（§3.1 單一 writer）

**主體是 A 線，但「問你」那一段必須由 B 做** —— 那幾個檔案只有 B 能改。

| 工作 | 檔案 | 線 |
|---|---|---|
| 發 VerificationReceipt、查驗、防重放 | `lib/omos/runtime.rb`（＋可能新增 `verification.rb`） | **A** |
| 寫入 `personal_acceptance_ref` | `lib/omos/runtime.rb` | **A** |
| materializer（Candidate → Record） | `lib/omos/runtime.rb` | **A** |
| 逐筆問「要把這筆正式收進你的記憶嗎？」 | `lib/omos/review_ledger.rb`、`skills/` | **B** |
| MCP 的同意入口 | `lib/omos/mcp_server.rb` | **B** |
| CLI 的同意入口（若需要） | `lib/omos/cli.rb` | **B** |

### 順序：沿用 B1 的先例

```
A 先交出 seam  →  B 只負責薄接
```

**B 不得在 `mcp_server.rb`／`review_ledger.rb` 自己判斷「使用者是否同意」。**
同意的判準、receipt 的查驗、Record 的建立，全部由 A 的 Runtime 決定；
B 只把問題呈現出去、把答案原樣交回來。

這與 B1 的既有約束同形：「B 只負責把 A 提供的 seam 回傳出去，
不得在 `mcp_server.rb` 自己做 ACL 過濾」。

## 分兩刀（依 authority seam，不依檔案大小）

### 刀 1：驗證（A5 ＋ A3）

```
S1  VerificationReceipt 產生        由 Runtime 發出，內容綁 candidate_ref／owner／tenant
S2  不可偽造                        模型與 CLI 參數都不得提供 receipt 內容；
                                  只有 Runtime 自己的查核路徑能發
S3  receipt 必須被解析，不是 present?  subject == candidate、owner／tenant 相符、
                                  未被重放到別的 candidate
S4  查核結果可讀回                   verification_status 由 NOT_RUN → PASS／FAIL，
                                  且 receipt 內容本身讀得回來
```

### 刀 2：你確認 ＋ 轉換（A6 ＋ A4）

```
S5  逐筆確認問題                    每一筆要採納的都單獨問
                                  「要把這筆正式收進你的記憶嗎？」
S6  明確同意才升格                   只有明確同意才產生 personal_acceptance_ref；
                                  **未回答＝保留提案、拒絕＝保留提案**
S7  三件事都不等於同意                「開始回顧」「保存問答」「完成關帳」
                                  任一都不得推導出同意
S8  materializer 是唯一路徑          Candidate → Record 只能走它；
                                  generic write 仍一律 fail closed
S9  AI 先查核再展示才問               順序固定：查核完成 → 展示要採納的內容 → 才問
```

## Acceptance（Owner 明定：不能只改狀態或顯示成功）

```
A1  同意之後，store 裡**真的有一筆 PersonalMemoryRecord**（不是狀態欄位變了）
A2  那筆 Record 的**內容讀得回來**，不是只有 ref
A3  讀得回**查核紀錄**（VerificationReceipt 的內容，不只是 ref 存在）
A4  讀得回**確認紀錄**（哪一筆、何時、使用者答了什麼）
A5  未回答 → 仍是 Candidate，且 store 裡沒有 Record
A6  明確拒絕 → 仍是 Candidate，且 store 裡沒有 Record
A7  「開始回顧」「保存問答」「完成關帳」三者各自單獨發生時，都**不**產生 Record
A8  receipt 重放到另一個 candidate → 拒絕
A9  generic write 試圖直接建 Record → 仍 fail closed
A10 真人驗收：Owner 在沙箱裡實際答「要」，事後讀回 Record ＋ 查核 ＋ 確認紀錄
```

**A1／A2／A3／A4 必須從 SQLite 直接讀出來驗證，不得只看 CLI 輸出。**
（依既有教訓：operation journal 是證據，不是保護；狀態文案不能單獨證明完成。）

## 不做

- Touch ID／在場確認（Owner 已排除為門檻；既有 gate 維持預設關閉）
- 另開一套獨立確認流程（Owner 明確否決）
- 升格到組織／公司可見（那是另一條邊界，不在本卡）
- 回溯既有 Candidate（沿用 G1 的 J3 先例：不回溯）
