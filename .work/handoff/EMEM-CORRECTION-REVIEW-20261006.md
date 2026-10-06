# Review 交付包｜改掉記錯的（更正與取代）

```
base       fa5286d
review     4f29313      ← 單一 commit
card       .work/CARD-PERSONAL-CORRECTION-20261006.md
reviewer   唯讀、對固定 commit；只有 P0／P1 阻擋
```

## 0. 做出來的東西

```
$ correct propose --record <ref> --kind INVALIDATE --evidence <ref>
提案 urn:omos:personal-memory:correction-proposal:…
  要做的事: INVALIDATE
  證據: 1 條
（還沒生效——接著 correct verify 再 correct ask）

$ correct verify --proposal <ref>
查核 PASS
  PASS  CORRECTION_EVIDENCE_PRESENT   更正證據 1 條（沒有證據的更正只是改口）
  PASS  CORRECTION_EVIDENCE_RESOLVES  evidence envelope 解析到
  PASS  CORRECTION_TARGET_RESOLVES    target 記憶存在

$ correct ask --proposal <ref> --receipt <ref>
目前的內容：
  # 改用 WAL
  備份只要帶走 .db 就好。

要作廢這筆記憶嗎？（改用 WAL）［urn:omos:…correction-proposal:…］

$ correct apply --proposal <ref> --receipt <ref> --answer "對，這筆記錯了"
已記下：ACCEPTED　你的回答：對，這筆記錯了
已生效：INVALIDATED
舊的紀錄仍然保留：urn:omos:personal-memory:record:…
```

## 1. 關鍵設計決定（請重點挑戰）

契約的 statement 說舊記錄 **"moves to the lifecycle status mapped from
correction_kind"**，但同一份契約的 `forbidden` 也列著
`in_place_record_overwrite`，而且 store **用 SQLite trigger 擋 UPDATE**
（召回卡實測過，直接 `ConstraintException`）。

我的解讀：**「移到」不能是改那一列。**

```
Record 列上的 record_status 永遠是建立當時的 ACTIVE（append-only 的事實）
「現在是 SUPERSEDED／INVALIDATED」由 MemorySupersessionReceipt 表達
現況一律經 EffectiveState 推導——單一來源
```

這同時滿足 `history_erasure: forbidden`：舊列原封不動，receipt 永遠保有
`old_record_ref`。**如果你認為這個解讀偏離契約，請以 P1 退回。**

`EffectiveState` 因此從「candidate 的現況」擴到「record 的現況」。

## 2. 途中兩個被產品自己擋下來的錯誤 —— 兩次都是產品對

### ① 我想重用原記憶那筆 candidate 的查核憑證

evaluator 判成重放。**那個拒絕是對的**：`correction_flow.steps` 把 VERIFY 排在
CORRECTION_PROPOSAL 之後，所以更正查的是**提案與它的證據**，與原記憶當初有沒有
證據是兩件事。

於是加 `verify_correction!` 與三條更正專屬的 check，subject 是提案本身。

### ② 我把 support-link 用的嚴格 resolver 直接拿來驗更正證據

於是永遠 FAIL（更正證據沒有 anchor 可配對）。改成明確的第二支
`evidence_only_resolver`，**不用「key 在不在」隱式切換模式** —— 同一支靠參數
形狀分流，下一個讀的人會以為更正也驗了 anchor，而它沒有。

### 連帶：兩個 receipt 的 subject 擴成封閉的兩種

`VerificationReceipt` 與 `AcceptanceReceipt` 的 `subject_candidate_ref` 現在
允許 candidate **或** correction proposal，從契約的 `subject_allowed_kinds`
讀。**不放寬成任意 resource** —— 那會讓為某一種決定留的同意被當成另一種決定
的同意。

## 3. 契約與 validator

兩個新 resource 的欄位用 `required_fields_ref` 指向 `correction_flow`，
**不複製清單**（複製就會漂移）。

`evaluator` 與 upstream `validator` 都加了同一條 ref 解析。validator 原本只讀
`required_fields`，會把這兩個 resource 判成「必填只有 identity 一欄」而 FAIL。
那條斷言的意圖是「identity 欄位必須在真正的必填清單裡」，清單放哪裡不影響
意圖，所以是**跟著解析而不是放寬判準**：解析不到仍當空清單，照樣失敗。

## 4. 測試

`test/correction.rb` 16 條。正面斷言**全部從 SQLite 直接讀**。

```
A1  作廢後召回不回它，但列仍在（raw_row 直接確認）
A2  取代後舊的指向新的，新的仍有效，舊列仍在
A4  查核 FAIL → 連問都不准問
A5  跳過「問過」→ 拒絕
A6  AI 代替使用者同意 → 拒絕
A7  SUPERSEDE 沒有新記錄 ref → 拒絕（兩層各自測）
A9  更正路徑沒有任何 DELETE（原始碼斷言，只看程式碼不看註解）
A10 generic write 偽造 supersession receipt → 拒絕
A11 空證據 → 拒絕
```

七個變異各自轉紅、還原後全綠。

### 變異 6 第一次沒轉紅，我追到底

拿掉 `receipt_problem` 裡「SUPERSEDE 必須指名 new_record_ref」那條檢查，
測試仍然綠 —— 因為 evaluator 的錯誤訊息也含 `new_record_ref`，我原本的
`assert_match` **分不出是哪一層擋的**。

所以補一條直接測發行端那一層，並帶前置條件（補上欄位後其餘必須合格，
否則失敗可能來自別的欄位）。之後變異 6 轉紅。

## 5. 回歸

```
3a 164/164   3b 87/87   3c 508/508   upstream 5/5
三個 validator PASS   drift 9 files PASS
g6 32+6   verification_seam 10   promotion_to_record 15
promotion_repair_01 12   recall_bounded 36   mcp_tool_calls 16
correction 16
surface_coverage 6（957 秒，真的 spawn，**12 支工具全部被實際呼叫過**）
```

工具從 8 支變 12 支，三條守門斷言逐一列舉更新，3b 的 manifest 跟上。
`surface_coverage` 的枚舉下限也提高到 13（12 ＋ Codex 的 bind tool），
否則它會變成空檢查。

## 6. 我自己知道的弱點

1. **AMEND 與 SUPERSEDE 都映射到 SUPERSEDED**，只有後者要求 `new_record_ref`。
   這是契約直接寫的，我沒有發明兩者的語意差別——但**我也不確定 AMEND 在
   產品上的意義**，目前它等於「被取代但不指名接替者」。
2. **更正本身不產生新內容**。SUPERSEDE 要先用既有的升格流程做出新的那一筆，
   再把它的 ref 傳進來。沒有「一步改完」的路徑。
3. **`runtime.rb` 1200 行**（上一輪 941）。重構卡已開，本輪沒拆。
4. **evaluator 588 行**，同樣超標。
5. **更正沒有真人驗收。**
6. **多次更正同一筆**：`EffectiveState` 取最後發出的那張 receipt，舊的都留著，
   但我沒有為「連續兩次更正」寫測試。

## 7. 請你回答

```
Q1  §1 的解讀（「移到新狀態」＝發 receipt 而非改列）是否偏離契約？
Q2  §2 的兩個 subject_allowed_kinds 擴充，有沒有讓升格那條路變鬆？
Q3  §3 的 required_fields_ref 解析，validator 與 evaluator 兩邊是否真的同義？
Q4  §6.6 的「連續兩次更正」有沒有我沒看到的破壞路徑？
Q5  還有哪一條測試可能在不該綠時綠？
```
