# SSP-362／363 CUA 假權限組驗收通過

Owner 本輪明示同意四份候選送官方 Claude Code＋Gemini，問題修正後複驗。本批先按假 CUA 權限組驗收，通過關閉兩票，正式 CUA 接線待 Owner 與工程師確認。

受測來源73f35e2590c1c5cca9267664f4befc5ef8b9ad9c，四檔摘要53f360caa0c14dfba800f0f0cf52cf73a5376e4ed76438f92c0358c6e9801ab7。公司交付工作樹逐檔重核相同。官方Claude原問題線f5f612c1與Gemini原對話對此摘要均回GO，沒有blocking finding。有效件逐摘要選取，原問題線歷史NO_GO與修正證據保留。

## 假 CUA 與權限差異

正常server main由可信啟動端注入假CUA，沿同Store及HTTP handler。五種身分同查詢實取common、common＋rd、common＋finance、全部三筆、空結果。HTTP payload不能自填身分／組別擴權。7項新增驗收涵蓋異身分receipt拒絕、換組及來源撤權、原引用、SIGKILL重啟、復權同回執、限權面向與A／B各側衝突、chunk讀中撤權、停用及CUA故障。逐身分實際回件矩陣保存在acceptance.json。

完整原開發工作樹206 tests PASS／60.199秒。公司交付以5a8047d為基準、僅整合362／363相關提交，再跑190 tests PASS／31.664秒。兩個受測範圍都有相同四檔來源。交付不包含358／365後續評估程式。前版5a8047d的Store程式已實讀同一合成Store，核准內容與檔案bytes一致，可保留原資料回退。

## 審查與交接

兩方皆靜態審查內嵌固定來源及同版驗收，沒有執行外部工具。主線負責上述實測。非阻塞觀察保留於CC-report.json、GEMINI-report.json，包含正式CUA adapter契約／來源文法／deadline及固定錯誤碼、更多邊界斷言、舊docstring及正式launcher待adapter的說明。這些由工程師接線時核對，未將假CUA當正式服務認證。

本批正式CUA登入／權限組協定、正式員工帳號及公司環境接線留後續工程師確認。公司Host現在必須明示注入authority；缺接點在bind與資料建立前exit2，原工作台與私有Store保留。回退時停止新增Host入口，切回已發布前版程式，原資料及回執保留。

前次外送拒絕已由Owner本輪針對固定四檔的具體同意解除。資料只含通用程式與假身分／假來源，排除憑證、真帳號、客戶及正式業務正文。審查原件留原工作樹，Git收精簡報告、候選、原件指紋、驗收與回退測試。

## 關單回讀

SSP-362／363均已透過Test Pass轉完成，statusCategory及resolution皆為完成，獨立getJiraIssue回讀相符。關單留言39418／39419。MNG-523保留原標題，只將尾端完成數更新5/26，已回讀。公司分支codex/company-knowledge已推送並核55176c905781f0a92610dddca22972e71adda5ff。正式CUA接線仍按Owner定案待工程師確認。
