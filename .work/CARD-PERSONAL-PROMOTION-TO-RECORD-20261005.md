---
id: PERSONAL-PROMOTION-TO-RECORD-20261005
status: DONE（repair-01 取得 GO 2026-10-05；A10 真人驗收待 Owner）

**真人驗收 2026-10-07 PASS**（Owner 本人執行）。四樣東西全部從 SQLite 讀回：
內容、查核 PASS 6 條、`ACCEPTED / 由 USER 決定`、更正 `INVALIDATE → INVALIDATED`。
答案存成 `好，收進`——Owner 按 Enter 早了一個字，它原樣存了他實際打的字，
證明那句同意不是罐頭字串。詳見 `EMEM-OWNER-ACCEPTANCE-RESULT-20261007.md`。

type: implementation
lane: A
mainline: CC
owner_ruling: 2026-10-05「選 A」
traces: A3／A4／A5／A6（EMEM-REMEDIATION-TWO-LINE-SPLIT §2.3）、SSP-289
---

# 讓提案真的變成記憶（Owner 裁決：A）

## 狀態

```
2026-10-05  實作完成（60230d3 查核／6aa40a3 確認與轉換／28efa88 入口）
2026-10-05  第 1 輪 review NO_GO，五條 P1
2026-10-05  repair-01（22bfb93）→ **GO**，無新增 P0／P1
            交付包 .work/handoff/EMEM-PROMOTION-REPAIR-01-REVIEW-20261005.md
```

**剩 A10 真人驗收**（需 Owner 實際答一次），入口與預期結果見
`.work/handoff/EMEM-PROMOTION-OWNER-ACCEPTANCE-ENTRY-20261005.md`。

**reviewer 的唯一回報限制（必須遵守）**：
> 不得宣稱「真人同意不可偽造」；本輪交付的是**可稽核的**正式問答路徑。

延後兩項，各自已開卡：
- `CARD-PERSONAL-EFFECTIVE-STATE-PROJECTION-20261005`（reviewer 的 P2）
- `CARD-PERSONAL-RUNTIME-REFACTOR-20261005`（重構債）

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

## 執行者：CC 做全部（Owner 2026-10-05「都你做 gpt review 就好」）

**A／B 雙線切分已撤銷。** `EMEM-REMEDIATION-TWO-LINE-SPLIT-20261001.md` §3.1 的
逐檔單一 writer 所有權表**不再適用** —— `mcp_server.rb`、`inbox.rb`、`cli.rb`、
`review_ledger.rb`、`review_queue.rb`、`skills/` 這些原本只有 B 能改的檔案，
本卡由 CC 直接實作。

GPT／Codex 的角色是 **review only**，不派實作。

> 原本這裡寫了一張「A 做 Runtime seam、B 接問答介面」的所有權表，
> Owner 直接否決：不要分線。保留這段說明以免後續又自己切回去。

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
