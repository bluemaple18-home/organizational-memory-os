# SSP-361 本機恢復接縫收件（2026-12-16）
## 真模型與平台全流程驗證補齊（優先於下方MODEL_UNAVAILABLE歷史）

Owner追問未完成後繼續查因，發現桌面模型清單與隔離官方CLI清單混用。原config的openai_base_url指向loopback中繼，本次未啟用或修改該路由。由官方CLI `codex debug models --bundled` 明列的gpt-5.6-sol取代不支援的6.x名字，保持--ignore-user-config與原工具隔離，對固定合成fixture驗一次成功。這不是盲猜第四個型號或轉付費API。

官方CLI整理結果REVIEW_REQUIRED_WITH_RUNTIME_WARNING：12來源、7 topics／7提案、25條主張；引文／契約經原validator通過，結果維持待審，authority_attested=false。實際可取得usage：input_tokens18855、output_tokens2469、reasoning_output_tokens239；response_model僅requested_config來源，不冒充服務端型號證明；UNKNOWN類執行warning原樣留存、費用UNKNOWN。耗時以request/result檔案時間差記在附檔，包含CLI啟停與驗證，不當純模型延遲。

將這次真模型產物載入雙審修正版：Owner頁7個帶模型證據提案，一筆核准後一般讀者200；SIGKILL→不帶model-run-directory重啟→一般讀者直接200、受限角色404、同Store bytes完全一致、Owner可回讀原模型證據。所有程序finally回收、臨時Store清除。摘要見real-model-http-restart.json；原request/result保留/private/tmp/ssp361-official-catalog-model-20261216，未收入Git，僅合成資料。

因此真模型接點的MODEL_UNAVAILABLE blocker已關閉，135項回歸及同版雙審結論仍有效（未改審定5檔）。本機端到端整理→核准→讀取→重啟恢復已驗。正式公司網路／兩既有身分與常駐容量驗收仍依原票；Owner關單範圍選擇已提問，未回覆前不改票面AC／狀態或完成數，不擅將正式驗收改成合成驗收。

## 2026-12-16 Owner雙審後最新收件（取代下方早期審查待准許狀態）

Owner於互動對話明示「要送審 就雙審吧」，已對本次5份必要來源向官方Gemini＋Claude Code送審授權。另實際讀取ai-core官方審查常態授權原文，範圍及排除結果已寫入本輪review-request。沒有再次改動全域權限或擴為其他目的地。

最終候選commit `d24223aec54965a251f0bfda77911132c1f926f1`，5檔來源manifest digest `4a01f2fc7bd600992c9a66fec126b4700cb62e418380f4adb02dd118e1e5e747`。官方Gemini `gemini-4-neon-medium` 與官方CC `claude-opus-5`／high同版獨立回件均local GO、remaining_findings=[]，release均NO_GO。原件events保留原workspace，不收入Git；安全回件及trace SHA見本目錄R2報告與dual-review-evidence.json。

R1：Mainline真重現＋Gemini指出重啟只恢復種子記憶體權限，舊測試在先重送核准後才讀取而掩蓋缺口；Gemini另有非阻塞證據保存兩階段與整包覆寫finding。CC R1在240秒無final，未當有效件。Repair1由同Store核准history恢復讀取範圍，ids只含現行APPROVED；不擴demo-limited範圍，保留舊版引用。證據保存改同鎖update合併、失敗時於bind前exit2並明示同模型產物重跑。未宣稱提案／證據為單一原子交易。

135 tests PASS／21.912秒，包含8項專用恢復測試；重啟後先驗三種角色直接讀取及精確revision、清單、受限角色拒絕，再重送核准。另驗被取代種子不回現行ids但歷史可讀、保存失敗不改原檔、重跑不重複提案、證據合併及CLI不綁埠。第一次Repair1回歸發現原暫存錯誤訊息契約改動，已保留原訊息，僅持久保存失敗才顯示重跑提示。git diff --check PASS。

Mainline核對兩邊來源與工作commit完全一致。兩邊review-bundle的SHA皆 `b4a36d7a05f1ea8b906914ae197844a63eb41c310d1606ee70b9e4fe53b37abc`；其中F1重現歸屬文字在啟動各CLI前統一改為Mainline已重現，不是審查途中修改，程式／diff與5檔來源SHA未動。CC曾嘗試讀原workspace同名Store而被restricted拒絕一次，之後只讀已允許快照並完成必要符號核對；不能宣稱全trace無error。未有成功越界讀取或命令／寫入工具。Gemini工具事件僅read_file、ACTIVE／DONE，路徑全在原允許快照；useG1Credits=false。

仍有邊界：模型證據兩階段中斷需同--model-run-directory重跑；其他行程追加的證據不即時刷新記憶體快取，同鍵仍為後寫者覆蓋。這是合成限時服務的非阻塞限制。真正公司Host、兩身分/LAN、真模型成功與容量／常駐／部署驗收尚未完成；SSP-361整票仍開發中、母票3/26，未改Jira、未push／merge／deploy。所有自啟測試程序已回收，暫時.venv及.tools連結已移除。


狀態：本機恢復切片PASS；整票IN_PROGRESS，非正式公司服務交付。分支codex/ssp-361-service-recovery，基準403bfe70a801c30b0e7aa1d4cb821369c65ce3ff。Owner本次只授權續作開發，未push、改Jira、合併或部署，母票完成比例仍3/26。

## 已實作及實測

原knowledge_test_server.py新增--store-directory，沿原CompanyStore同一knowledge.json保存合成服務標記與模型證據；不新增DB、writer或排程。預設仍TemporaryDirectory、127.0.0.1、900秒期限。持久模式禁止重播review-workflow-demo種子；其餘種子只重送原操作，不重新核准新版本。

四項真程序／檔案測試PASS：SIGKILL後同port重啟，提交與核准回執原樣、檔案bytes不變；受限及未知角色拒絕；foreign／損壞Store、755權限、symlink及非DEMO scope原檔不改且exit2無Traceback；SIGINT退出0後不帶模型種子仍恢復模型證據。

全分支131 tests PASS／24.218秒，專用4 tests PASS／0.976秒。初次完整回歸缺既有.venv連結，補環境後通過；測試時使用原產品uv環境及既有tokenizer快取，不宣稱全新安裝或正式公司身分已驗。首次專用模組不慎匯入測試class造成重複收集，已改模組匯入；四項新測試首輪本身即PASS。測試log附同目錄。

## 真模型及審查阻擋

官方Codex CLI 0.148.0-alpha.9，主機login status為Logged in using ChatGPT。固定合成整理先用gpt-6.2-sol，再依既有config的gpt-6.1-sol，各一次，兩輪均CODEX_EXIT_FAILED／MODEL_UNAVAILABLE，cleanup CONFIRMED／REAPED。兩次同類無進展後停該路，不做第三輪型號猜測。已保留固定請求與失敗輸出，未切付費API；實際用量／費用UNKNOWN，不能列真模型工作成功。安全摘要見model-attempts.json。

Gemini獨立review的5檔精確唯讀呼叫遭自動核准拒絕，未啟動該模型審查，沒有有效review verdict。理由：未明示授權這些公司來源向Gemini外部服務傳送。未改走其他模型／入口繞過。候選清單與唯讀設定保留於原workspace的同名reviews/SSP-361-20261216目錄；需Owner明示准許後才可送。Mainline已核diff與本機測試，不能冒充獨立雙審。

## 下一接點及回退

先處理CLI模型可用性／既有正式接點差異，不擴成新runtime。正式兩身分／同公司網路、可信來源用途、常駐容量／監控／停損與逐副作用回退仍按SSP-361原AC驗；本輪僅短時loopback測試，沒有啟用LAN或常駐。

回退程式為撤回本次原入口及測試變更；保留私有持久目錄，不刪提交或歷史資料。停止服務使用前景Ctrl-C，本輪每個自啟程序已wait回收、socket由OS／server_close釋放；本輪資料TemporaryDirectory自清。原服務不用--store-directory仍維持原暫存行為。
