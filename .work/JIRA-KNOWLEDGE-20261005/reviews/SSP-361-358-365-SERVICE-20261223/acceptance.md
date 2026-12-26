# SSP-360／361／358／365 階段驗收完成

四票均已驗收並關單，總票保留原標題，只改為 **9/26**。結案日期依 jira-final-readback.json 的實際 updated；資料夾保留原測試日期，不冒充結案時間。

固定程式候選 `fb126314535ce675b64d1302fd3f5f07d3d49142`，12檔摘要 `701e58c160624f957def758452100f2a5ca6c51a5d6600cb65860cbd36acc78d`。官方 Claude Code（claude-opus-5／high）與 Gemini（gemini-4-neon-medium）同版獨立雙審均 GO，blocking findings 空。原對話續審，未接MCP。審查者基於同版原始碼與主線實測原件，未聲稱自行重跑。

| 票 | 完成與證據 |
|---|---|
| SSP-360 | 既有入庫／精確來源版本；CLI、Store、Store測試與已發布c807e2b逐位元一致，見ssp360-unchanged.json；223項回歸通過。 |
| SSP-361 | 原CompanyServer補容量准入、health、check-only、有限前景期限；服務6項通過。本機NIC＋TLS三種假CUA身分資料集不同；真模型一次、SIGKILL同Store重啟回執不變、撤權404／復權200。 |
| SSP-358 | 同Store的CompanyHost查用進入原UI；實際回報v2、已解決／同仁回報，待回報3→2、完成1，保留證據未核對，console空；重啟回執不變。 |
| SSP-365 | 正常HTTP評估入口真呼叫既有Codex CLI gpt-5.6-luna一次；usage/warning與引用保留、實作UNKNOWN；同attempt重啟零重呼、timeout/quota故障留metadata。 |

完整223項PASS／65.181秒；最後服務6項PASS／4.068秒；整合PASS／17.791秒。UI由瀏覽器實際觀察，額外沙箱HTTP讀回未取得，不偽造第二份證據。

本階段依Owner明示使用假CUA及有限前景服務；正式CUA、常駐及production待工程師，production仍NO_GO。TLS使用臨時自簽與明示client cafile，無全域信任或瀏覽器安全繞過。NIC為同機獨立TCP，不冒稱兩台實體機。容量正常留量有量測，故障用注入，未填磁碟或swap壓測。health僅可讀性，不是資料完整性保證。完整非阻塞觀察及取捨見acceptance.json及雙審原報告；最終候選不因非阻塞建議再擴張。

通用devflow completion gate因既有卡片缺通用契約仍FAIL；沒有為造PASS另建流程。具名驗收程序已結束、測試Store與憑證已清理。Jira寫入沿已登入Chrome頁面，另以個人Python唯讀入口確認四票status／resolution完成及9/26，無新增OAuth scope。

回退：停止具名驗收程序，撤入口增量；保留knowledge.json、歷史與回執。Store保存與重啟保留資料已實測；未部署故不宣稱production回退。
