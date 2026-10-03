# G6：真 Host 接續與同一行程多輪

狀態：SUPPORTED_PATH_OBSERVED／CONTINUE_STILL_BLOCKED；不是 G6 完成。
基準 B `de286dc`，核對 A `467b8aa` 的報告及 REPRO；未 merge／rebase。
A 相對共同程式基準 `7d87d0b` 只有交接證據與 upstream 測試註解，沒有待吸收的產品修復。
M1／N1 修正版照 Owner 裁決：entry/session_start、cli、review_ledger 由 B 維護。
B4 維持 DEFERRED。

## 先驗證，不猜新的 authority

使用 root-cause-triage：保留 continue 的失敗，同時測明確 ID 與單行程。
未加入 cwd／最近 session／PID 對應 registry／模型自填 ID，也未改 Runtime。
產品只有契約 evidence 的事實更正；G6-b 沿用已交付的 hook 方法路徑，不新增安裝副作用。

Claude CLI 2.1.288；同一沙箱在下列呼叫實際得到：

| 路徑 | Hook payload／env | MCP env | 結果 |
|---|---|---|---|
| startup | 1cbf9c3c-1aed-412f-bc6d-e2a5ca22b892 | 同左 | AI 自然詢問回顧 |
| --continue | 1cbf9c3c-1aed-412f-bc6d-e2a5ca22b892 | 8eff673d-0442-4ddd-b64a-e0bc4bcc44e6 | MCP_NO_SESSION_RECORD |
| --resume 1cbf9c3c-1aed-412f-bc6d-e2a5ca22b892 | 原 ID | 原 ID | Read skill、MCP read、提問成功 |
| 同一行程 stream-json 三輪 | b744e2a9-10f3-4694-bb6f-a8f2051260b9 | 同左 | 主動詢問→讀取→提問→依回答整理→等待確認 |

官方說明也明列相同限制：[Claude Code 環境變數](https://code.claude.com/docs/en/env-vars)。
該頁 CLAUDE_CODE_SESSION_ID 表列說明：明確 resume ID 會對齊，continue／未指定 ID
的 resume 可能把初始啟動 ID 傳給 MCP。不能把 A 報告的 resume 概括為所有接續路徑。
上游歷史問題：[anthropics/claude-code #64412](https://github.com/anthropics/claude-code/issues/64412)。
未依發行說明推定本機已修好；以上均由本機重播確認。

## G6-b 實際方法載入（不是只檢查檔案存在）

第一次 continue 還遇到 Read 被 dontAsk 拒絕：測試未授權讀 sandbox artifact。
這是腳架的 permission denial，不能歸因為路徑失效或 Host 不會讀。
第二次只增加合成 HOME 的 Read allowlist，並明確指定 resume ID。
可觀測 trace 有 Read 的完整安裝版 SKILL.md 路徑及工具回傳本文，隨後 MCP read
回原文，AI 的問題引用那份內容。沒有全域 skill 註冊也確實走完方法載入。
結論僅是「hook 按需載入方法」這條路已實證；不是原生 skill 自動探索／註冊完成。

## 同一行程：不需要用 -c 才能測多輪

使用 Claude 原生 `--input-format stream-json --output-format stream-json`。
等每輪 result 事件後，才送下一則使用者輸入；同一子行程、同一 session ID。

1. 「早安」→ AI 主動問是否現在回顧。
2. 「可以，現在開始。」→ Read 方法、MCP 讀原文；問是否保留測試資料及是否公司跟進。
3. 「這是我刻意放的測試資料，請保留，不需要讓公司知道。請先整理給我看，先不要關帳。」
   → AI 整理為 UNSEEN、不公司跟進，明說尚未關帳，等待最後確認。

結果是合成使用者對答，不是 Owner 本人的產品驗收或真實關帳同意。
只開放 Read／MCP read，**沒有寫入／關帳工具權限**；所以本輪不能證明 AI 在有寫入
能力時也不會提前關帳，更不能把零 closeout 算成 step 6 PASS。
最後確認→提交→回讀結果仍未驗證。

## 證據與重播

`.work/evidence/g6-b-20261003/`：

- `startup-continue-results.jsonl`：原始結果欄位與 permission denials。
- `resume-observable.jsonl`／`live-observable.jsonl`：保留文字、tool_use、tool_result、result；
  移除模型 thinking、Host init 清單與用量等非必要資料，未改寫工具結果。
- `ids.jsonl`：原始 hook／MCP 邊界識別值。
- `fixture-probe.rb`／`host-probe.rb`／`same-process-probe.rb`：本機實跑腳架快照。
  含此次本機 B worktree 路徑，移機須換成對應 worktree；不是安裝產物或產品入口。

run 欄位注意：明確 resume 的 wrapper 帶 64f252bc-e771-46bb-8f48-5ca92342a156；
same-process 重用了該 wrapper，**不能把 run 字串當成兩次執行的唯一關聯證據**。
同一行程的判定採 runner 的單次 popen3 與所有 result／tool event 相同的
b744e2a9 session ID；原始 log 留存而不改造。早期 startup／continue 記錄沒有 UTC／run，
透過隔離 fixture 及逐輪 result 的 session ID 關聯，證據限制如實保留。

重播在 `<B-worktree>/product/personal-memory` 用 Ruby 3.4＋bundle：先執行
fixture-probe 建新合成 HOME，再將輸出的 fixture 路徑傳給 host-probe 或 same-process-probe。
same-process-probe 需要 host-probe 先產生 settings／wrappers；兩者都需可用的 Claude 登入。
每次執行會呼叫真模型並產生費用，不是預設 conformance；未使用跳過權限開關。
產品 HOME／Store／MCP／hook 都是合成 fixture；Host 保留自身登入與 session 記錄，
不宣稱正式 HOME 零接觸。未複製憑證、未修改正式產品設定、未啟用排程。

## 未解決與必要裁決

G6-a 的 --continue 仍未修復。現有可信來源在該路徑不提供一致 ID，根治需上游改進或
另一個經驗證的 Host 原生可信來源，不能用第二套 authority 填洞。
在這以前，是否接受「明確 --resume <id>」作為現階段支援邊界，須由 Owner 決定；
本輪未自行把 continue 移出需求，也未把 workaround 算根治。
G6 最終狀態保持未完成。

## 驗證

契約只改 evidence 文字，mechanism／env_var／schema 及授權程式均未改動。
原件與 packaged governance 同步；第一次只改原件，漂移閘確實擋下 3c／upstream，
同步後重驗。3a 164/164、3b 87/87；upstream 最終 4/4。
JSON 證據逐行可解析；YAML 原件／package 一致；diff check 通過。
3c 最終 506/506 PASS（exit 0，無 N/A），紀錄：`/private/tmp/g6-1003-3c-final.log`。
