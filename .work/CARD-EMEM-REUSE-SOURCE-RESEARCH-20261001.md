# EMEM｜A／B 線既有實作與可重用來源搜尋

## Objective／status

- ID：EMEM-REUSE-SOURCE-RESEARCH-20261001
- 狀態：READY_FOR_GPT_RESEARCH（已開票，尚未派送或執行研究）。
- 執行者：GPT；本票只交付研究證據及建議。
- 核心問題：A／B 補救工作哪些已有可執行實作可重用、哪些只缺產品接線、哪些確實需要新寫？避免重造既有輪子，同時不得把契約或範例當作已交付功能。
- traces_to：EMEM-06 原始成功條件，以及雙線切分任務書 A1～A6、A-seam、B1～B5。

## Scope／優先序

1. A5／A6／A3／A4：Verification、Human Authority Provider、receipt issuance／解析／candidate-owner-tenant 綁定／防重放、唯一 Record materializer。
2. A-seam／B1：授權先於資料取回的既有路徑、MCP 回傳內容。
3. B2：Inbox#import 與 evidence snapshot 的共用入口、MCP trusted binding 如何傳遞；核對授權失敗前是否已產生檔案副作用。
4. B4：既有 historical comparison evaluator、分類規則、輸入輸出與 runtime 可用性；不得只找到 category enum 就宣稱完成。
5. A1／A2、B3／B5：核對已知可重用部分與修補結果，作為防止重寫的參考；不重開已核可 B3／B5。

Recall、Correction、Evidence Profile、L1～L4、Minimal Evidence Package、公司 Promotion 若找到相關來源，可列後續附錄；不擴大本輪實作範圍。

## Evidence refs／必讀起點

- `.work/handoff/EMEM-REMEDIATION-TWO-LINE-SPLIT-20261001.md`：工作項、所有權、checkpoint、traces_to。
- `.work/handoff/EMEM-DELIVERY-GAP-AUDIT-20261001.md`：已確認缺口；注意後續補正。
- `文件/待辦補充-個人知識庫Harness-20260830.md`：同時查看 current 與 `2ed2705` 原始版，不能用 current 否定歷史。
- `規格/v0.1/personal-harness-integration.yaml`、`scripts/lib/`、對應 validators／fixtures。
- `product/personal-memory/lib/omos/`、`product/personal-memory/governance/`、`product/personal-memory/test/`。
- `.work/CARD-HUMAN-ONLY-CLOSEOUT-AUTHORITY-20261001.md` 與 `.work/handoff/HUMAN-ONLY-CLOSEOUT-AUTHORITY-RESEARCH-20261001.md`：先核實現有 E 方案研究與最新決策。
- B 線 `9aef252` 及其 `.work/handoff/EMEM-B3-B5-CHECKPOINT-20261001.md`：B3／B5 已 APPROVE。
- 開始時記錄 main、A、B 各自 HEAD 與 dirty 狀態；A 線可能施工中，搜尋結論必須鎖定實際讀取的 SHA／檔案狀態。

## Constraints／搜尋要求

- 先查本 repo 的 CodeGraph；未索引時用 rg、Git history 查 source、call sites、tests。包含 root 與 packaged governance，辨認來源與複製品。
- 再查有明確缺口的外部來源：官方文件、官方 SDK、原始 repo／測試。每一高優先缺口最多保留三個值得採用的候選；沒有合適候選就記錄查過的來源與淘汰原因。
- 外部來源附 URL、版本或 commit、查閱日期、授權條款、目前依賴／平台限制；不可只引用搜尋摘要或行銷宣稱。
- 對人類授權，明列威脅邊界：防模型／tool caller 自填欄位，還是防同 UID 程序？平台能證明什麼、不能證明什麼？不得把 Touch ID 成功、有效簽章或非空 receipt 各自單獨等同「該人同意該 Candidate 的該 action」。
- 每個候選說明 why_not_less、why_not_more、do_not_absorb；優先現有 Runtime／SQLite／evaluator 的小幅接線，禁止因外部專案功能齊全就引入第二套 authority、writer、runtime 或資料庫。
- 唯讀搜尋不授權安裝、執行外部程式、下載執行碼、修改產品／契約、建立正式資料、push／merge 或改變兩線所有權。
- 本票不暫停 A1／A2 止血，不解除 B1 的 checkpoint-2 依賴；研究發現若影響現行方案，交付帶證據的變更建議，由 Mainline 裁決。

## Acceptance／必要交付

交付 `.work/handoff/EMEM-REUSE-SOURCE-RESEARCH-20261001.md`，至少包含：

1. A1～A6、A-seam、B1～B5 對照表：工作項／要求／來源與 symbol／現有 consumer／測試證據／可重用程度／仍缺的實作／建議負責線。
2. 每項明確分類：可直接重用、需薄接線、僅契約／測試範例、需新增實作、尚待驗證。沒有找到不能寫成確定不存在；附搜尋範圍。
3. 可重用項附實際 API、input/output、call path；區分 validator、fixture、production path，不能用檔名或關鍵字命中判斷可用。
4. 外部候選附原始來源、相容性與授權條款、最小吸收內容與不吸收部分；未執行的範例標明「靜態研究，未實測」。
5. 逐項列「可省掉哪些新寫程式／仍必須新寫什麼」，避免沒有依据的工時或節省比例。
6. 給 A、B 各一份可直接使用的結論：優先採用的既有入口、必要改動、blocking decision、驗收反例；任何剩餘不確定性保留清楚。

完成研究 ≠ 採用候選 ≠ 功能已交付。不得自行把 A／B 工作項改成 GO。

## Handoff／可貼給 GPT 的啟動指令

請執行本票的唯讀研究，先盤點 repo、歷史版本與現有 E 方案，再針對真正缺口搜尋外部官方文件／原始碼。逐項交付 A／B 線的重用證據與最小必要新實作，不改產品、不安裝依賴。把結果存至本票指定的 handoff 路徑，列出未驗證項與需要 Mainline 裁決之處。
