# SSP-361 本機恢復接縫收件（2026-12-16）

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
