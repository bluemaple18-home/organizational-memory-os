# EMEM 補救 B 線｜B3／B5 定點交付包｜2026-10-01

狀態：APPROVE；B3／B5 checkpoint 通過（2026-10-01，依 Owner 於本對話轉交的互審結果）。前輪 REQUEST CHANGES 已撤銷。

## 交付範圍

- `B3`：Inbox 的 durable／transient memory kind 直接消費契約，不保留產品端第二份清單。
- `B5`：人工 `review due` 顯示安全轉義的 Candidate 摘錄與完整 URN；排程只輸出不含內容的 marker、週期狀態與數量。

`traces_to`：

- `B3` → Evidence 可追溯；capture/import 的 memory kind 必須與契約一致。
- `B5` → Weekly Grill 的 Knowledge Recovery／Discovery 與 batch confirmation 必須可由人讀懂。

## 實作證據

- `lib/omos/inbox.rb`
  - 移除硬寫的 `MEMORY_KINDS`／`REFUSED_KINDS`。
  - 改讀 `memory_kinds_phase_1`／`not_long_lived_memory_by_default`。
- `lib/omos/review_queue.rb`
  - queue item 帶出 Candidate 的 `statement_or_structured_content`。
- `lib/omos/cli.rb`
  - `review due` 顯示可讀摘錄與完整 Candidate URN，不再只印八碼前綴。
- `skills/weekly-review/SKILL.md`
  - 移除「Candidate 八碼等於 evidence digest 前綴」的錯誤指引。

## 反證與回歸

- RED：新增 B3／B5 行為測試後，`3c conformance` 為 `484/486 PASS`。
- GREEN：初次實作、互審修正前的結果為（最終結果見下節）：
  - `3a conformance：26/26 PASS`
  - `3b conformance：46/46 PASS`
  - `3c conformance：487/487 PASS`
  - 三個修改的 Ruby 檔皆 `Syntax OK`
  - `git diff --check` 通過

覆蓋從 484 增為 487，沒有退休或刪除既有檢查。

## Review repair-01：P1 排程內容外洩／P2 終端控制字元

- P1 成立：LaunchAgent stdout 持久化至 schedule.log，先前只驗 marker 不足。
  `--scheduled-trigger` 現在略過全部 Candidate 明細，保留 marker、週期狀態、數量與通知結果。
  新測試檢查整份 stdout／stderr 不含摘錄、標題、完整 Candidate URN 與 memory kind。
- P2 成立：人工顯示端將 ESC／C0（保留 LF／TAB 壓成空格）／DEL／C1
  轉成可見的 `\uXXXX`，同時套用於摘錄與 Candidate 明細欄位；Store 不改寫。
  測試實際匯入含 ANSI 清屏、OSC 標題、BEL、退格、CR、DEL、C1 的來源，
  驗證 CLI 沒有原始控制字元，且保留可見轉義與繁中內容。
- RED：修正前兩個新測試皆 FAIL，`487/489 PASS`，exit 1。
- GREEN：修正後 `489/489 PASS`，exit 0；3a `26/26`、3b `46/46` 維持通過。
- `cli.rb`、`conformance_3c.rb` Ruby syntax 與 `git diff --check` 通過。
- 新增 2 項測試，未刪減既有覆蓋；目前完整 B3／B5 相對原始基準為 484 → 489。
- 重播：在 `product/personal-memory` 以 Homebrew Ruby 3.4 的 bundle exec 執行
  `test/conformance_3a.rb`、`test/conformance_3b.rb`、`test/conformance_3c.rb`。
- 本次未部署、未檢視或清除使用者既有 schedule.log；修正只防止後續執行輸出內容。

## 邊界確認

- 互審確認 P1／P2 resolved，重跑 3a 26/26、3b 46/46、3c 489/489、Ruby syntax 與 diff check 全通過。
- 本次核可只涵蓋 B3／B5；B 線與整體 EMEM 閉環尚未完成。
- 既有 schedule.log 如曾含舊版輸出的內容，本次不主動清除；互審認定此已揭露風險不阻塞本 checkpoint。

- 未修改 `contract.rb`、`runtime.rb`、`規格/`、`test/support.rb`。
- 未開始 B1、B2、B4。
- B5 顯示的是 Candidate 既有的可讀摘錄；原始 evidence 的受治理讀取入口仍待 B1／後續工作，不宣稱已完成。
- 等 A 線 checkpoint-2 後才開始 B1。
