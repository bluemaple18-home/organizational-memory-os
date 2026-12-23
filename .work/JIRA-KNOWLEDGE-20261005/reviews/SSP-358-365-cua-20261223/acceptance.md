# SSP-358／365 CUA 查用接線驗收

本批候選 `2c1fb6716bfdb0f578096e4ef9d9d2c7107fbca1`，必要十檔摘要 `b588d5dd66f029c3ae54c0f86ba05a40230f0e4da0348e6a05ca6af62731415a`。原Store／查用／評估核心沿用，接回CUA Host本人的結果回報、待回報清單與一案明示評估。模型client／固定model／用途核准由可信啟動碼注入，caller不能自填身分、組別、模型或來源權限。沒有新增MCP、DB、writer或排程。

官方Claude Code claude-opus-5／high與Gemini gemini-4-neon-medium最後同版複審均local GO，無blocking。兩方均保留ticket completion NO_GO，不把本機切片當整票完成。原回件在repair2/CC-report.json與GEMINI-report.json；模型只讀內嵌來源，沒有冒稱自己重跑測試。原Claude背景逾一小時無final已停止，同線官方print成功收件；未換模型／帳號／橋接。Gemini credits=false，工具全禁。

217項同版完整複核PASS／67.992秒，11項CUA真HTTP測試PASS／38.672秒。含命中／查無結果、初步至最終、跨人批次原子拒絕、來源與用途撤銷、精確舊版、SIGKILL重啟、模型重送不重呼、保存begin／finish前後故障對帳。部分來源每第二次重核故障的舊版真反例是HTTP503但仍呼模型一次；修正後模型0、Store bytes不變。第一次備料與第二次備料都沿共享失敗集合阻斷，不送截短評估。測試為假CUA與合成client，歷史真模型證據另存，不冒充本輪真案例成效。

透明保留一次既有未修改逾時測試的KeyError raw_usage。原因未獨立證明；隔離1項1.078秒PASS，同候選不改或放寬測試，只完整再核一次217項全過。首失敗、隔離及完整複核原件均存repair2，不能抹除只列綠燈。

前版c807e2b的Store可唯讀新合成原件，非空案例／reported_solved／評估歷史與bytes相符；相關四份核心來源本批未改，已重綁最新候選。這只證前版讀相容，不是部署回退驗收。本人歷史回執保留知識識別／版本／來源metadata供回報，正文／模型輸入仍重核現行可讀權限。

保存OSError的503帶outcome_unknown；權限／格式保護維持原404。其餘503可能不帶旗標，缺旗標不能推論未寫入（例如回報保存後CUA才故障）。呼叫端都應用原request／report／attempt識別重送對帳；已保存評估收件但無結果不等於完成，也不自動再叫模型。其餘非阻塞觀察與Mainline取捨見acceptance.json，不新增票，不擴本批契約。

Jira讀票已沿用個人既有Python OAuthFetch／Connection實際成功，不需新增MCP／scope。Owner追問後已停止一切Jira MCP重試；原產品唯讀grant不作寫入備援。最新兩票與母票狀態見jira-final-readback.json。本輪沒有修改Jira、沒有關票或增加母票5/26；SSP365的SSP361前置、正式整合及持續服務仍待驗。正式CUA本就待Owner問工程師，不再誤追Jira身分授權，也不將重新接MCP當開發前提。

工作在codex/ssp-358-365-cua-integration-delivery，公司已發布仍c807e2b。本批未push、未啟LAN／常駐或部署。回退可撤Host／Handler接線並保留同Store原查用與評估歷史。

通用devflow completion gate對此既有Jira卡片／review目錄回FAIL，缺通用brief/context_manifest/status/result/evidence版型；保留completion-gate.log，不為造PASS新增第二工作流程，也不宣稱正式gate已過。產品測試／雙審與整票／發布判定分開記錄。
