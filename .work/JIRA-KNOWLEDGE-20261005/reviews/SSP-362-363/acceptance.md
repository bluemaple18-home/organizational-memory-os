## 最新本批假 CUA 驗收通過

Owner 明示本批按假CUA權限組驗收，通過關362／363，正式接線待工程師。固定四檔摘要53f360caa0c14dfba800f0f0cf52cf73a5376e4ed76438f92c0358c6e9801ab7已收官方CC＋Gemini同版GO，無阻塞。原開發工作樹206項、兩票獨立公司交付190項回歸通過。詳cua-groups-review/acceptance.md、acceptance.json及原回件。以下舊授權待回覆與JiraOAuth限制皆為歷史，本批以本節為準。

## 最新 CUA 假資料權限驗收

Owner 指定公司CUA身分與權限組，正式接線待工程師確認。本機候選73f35e2已驗五種假身分的同查詢差異與權限變動，7項CUA案例及全產品206項測試通過。原Jira登入設計停止作為公司預設。新版雙審外送被平台要求具體同意，尚無新版審查結論。詳cua-groups-review/acceptance.md及acceptance.json。以下先前JiraOAuth候選與GO保留為歷史。

## F1 修正版定版收件

受測程式 5afb6bc882110defb8ffe73ab904f115e800796b。六份來源摘要 8840c4160426d2bcfecb4c491b157c23adfd7ddff53f04df3c1991a86ddc6051。官方 Claude 原問題線與 Gemini 原對話均已回 GO，主線核精確摘要及磁碟來源相符，無未解阻塞。Claude resumed transcript 同時含舊 NO_GO 及新 GO，依本次摘要選最後相符回件。原問題線及完整本機文字保留，精簡報告收入 Git。

全產品 199 tests PASS，33.017 秒，含17項Host驗收。舊15列、每次200ms來源判定於96次、20.525秒逾時；修正版按量測設60秒有界預算，保留每檢查點新鮮驗權，129次、28.65秒完成。重用現有requests 2.34.2連線，Bearer逐次傳入，鎖內前後清cookie，關閉netrc及環境代理，TLS仍驗、重導拒絕、解壓後1MiB限制。新增provider路徑、跨身分、deadline及讀中撤權反例。uv lock --check --offline通過。

兩方非阻塞觀察仍保留，包括真網路延遲與語料成長的容量邊界、相同request_id改內容回404、來源格式支援範圍、連線與呼叫端timeout對齊、錯誤診斷等。正式環境仍須實測，GO僅涵蓋本次固定程式。

Atlassian連接器已回讀並完成SSP-362兩步轉待QA，SSP-363原已Ready for QA。兩票皆已回貼上述測試與雙審，comment 39411／39412。完成數3/26。OAuth已沿原Python Connection成功刷新，來源票及mypermissions 200，myself仍401，應用設定缺read:jira-user。Owner已明示同意新增scope，但實際應用管理頁未找到既有app，後續讀取遭平台自動核准用量限制拒絕。正式雙真人來源撤權待完成，兩票尚未關單。callback已逾時，無持續listener。

以下保留前批證據。

## 公司 Host 與身分接線接續

Owner 要求補完公司 Host 後直接續驗。任務分支 `codex/ssp-362-363-company-host` 已新增正常 `bin/knowledge_server` 入口與 `python/company_host.py`。OAuth 本人 API 核 accountId、公司 site、scope 及 active 狀態，沿同 Store、既有檢索回呼、精確版本與查用回執接線。來源與留言、面向及衝突各側分別核讀權，未知來源維持拒絕。POST 相容同公司 scope 欄位，身分與權限由 Host 決定。

固定修正版指紋見 company-host-R2/candidate-files.json。13 項 Host 回歸與全產品 195 項測試通過，26.829 秒。測試使用明示 FixtureJira、真 HTTP 子程序、私有 Store、SIGKILL 重啟。正常 launcher 另以可驗證自簽憑證實跑 HTTPS，無登入回 401，未播種知識。TLS 回歸驗空 TCP、明文 TCP 關閉後正常 HTTPS 仍可用。

Gemini R1 指出 TLS 同步握手可能在設定 timeout 前卡住。修正版先設定 timeout 再顯式握手，失敗關閉連線，並補真連線回歸。相同 Gemini 對話 R2 已回 GO。另修查詢欄位驗證、JSON charset、IPv4 訊息及同次 callback 重複來源檢查。保留非阻塞限制包含同 request_id 改內容仍回 404，以及真網路下多次重核的延遲需量測。Claude Code 官方 firstParty Pro 登入已核。R1 360 秒逾時，R2 較小固定來源與官方 macOS PTY 於 330 秒仍逾時，兩輪均無有效結論。原件保留，依同類失敗停損停止此路重送，雙審仍未齊。

真實 Atlassian 傳輸路徑已唯讀實跑，現有個人 OAuth access token 回 401 UNAUTHENTICATED，憑證檔未改寫。現有個人 Python OAuth 僅請求 read:jira-work 與 offline_access，公司本人 API 另需 read:jira-user。正式雙真人來源撤權尚未完成，兩票仍待正式 QA，母票 3/26。

回退時停止新增公司服務入口並保留同一私有 Store。已核對測試子程序回收，原工作區個人與 Ruby WIP 指紋相同。實測與雙審原件保留 company-host-R1／R2。此接續紀錄優先於下方尚缺 Host 實作的歷史描述。

# SSP-362／363 本批施工與驗收

## 最新驗收與雙審結果

Owner 明示同意這批十份候選來源交官方 Claude Code 與 Gemini 審查及修正後複驗。兩邊均已對修訂版 fd9afa77dc0d03906760fee06206637253ed0614 回覆本機 GO，沒有未解阻塞發現。正式公司環境的驗收結果仍是 NO_GO。下方先前送審的拒絕紀錄保留為歷史。

前一版兩方都找到 B 側單獨可讀時，文字摘要仍輸出提案 ID 與版本。測試原先只驗 JSON 欄位而漏掉摘要。新增斷言先在修正前重現，修正版讓單側遮蔽在讀取層完成，內部版本及可見側重核獨立保留，文字與 JSON 使用同一投影。雙側都可讀時仍會回傳提案版本。全套 166 項測試於 23.534 秒通過，含正常 HTTP 換版、封存、冷重啟回歸。26 題離線比較沿用本批原收件。

審定十檔摘要為 `a06437b1719631e39b6f0fd0204c3d2b0c44b176d4a143c3617a93686d43c4f0`。已核對兩份快照、審查包及 Git 檔案。兩方工具僅讀取，任何遭拒讀取次數均在 `dual-review-evidence.json`。外部工具原件留在原工作區，Git 收錄精簡報告、候選清單及測試證據。前輪細項中，Haystack 3.5.0 已由 pyproject 與 uv.lock 固定。對外維持相同安全拒絕訊息，正式環境診斷依實際接線驗收。重啟測試比對目前固定的歷史讀取回覆。

Claude Code 五項非阻塞觀察保留於 R3 回件。R3-1／2 是新增狀態或組包邊界契約變動時的防護建議，現有投影與組包不產生該狀態。R3-3／4 是測試細化與診斷訊息建議，本版已有單側、雙側、讀中撤權與版本變動的回歸。R3-5 是既有本機 Store 歷史結構損壞時可能拋出原生 AttributeError，正常 HTTP 入口會回通用 503，不回傳內容。底層異常型別列為剩餘限制。此輪已修兩批審查發現，保留上述非阻塞項目與正式環境驗收範圍。

本機開發驗收已通過。SSP-362／363 整票的正式身分與來源撤權場景仍待公司環境驗收。


Owner要求再挑2～4張續作，本批選362檢索＋363一致性。沿既有Python Store／BM25／tokenizer／matching與既有工作台；不新建知識庫、身份authority、DB、writer或快取runtime。

已有核心與上一公司支線相同，未重做。將缺失的四組驗收測試、固定8盲保留題及benchmark納入支線；benchmark原頂層匯入後續366改善模組，已改只有明示改善驗證函式才lazy import，使362／363可獨立重跑，不將366模組搬入本批。

新增兩條真HTTP流程：未核准→核准→讀者可查／受限角色空→封存→冷重啟仍不回過期投影；另一條同一來源查詢→Owner可見A/B分歧與主責／讀者不洩B→裁決待核准→核准換現行→舊版本引用跨SIGKILL重啟保持。兩條均PASS／2.134秒，獨立Store／程序自清。

全分支165 tests PASS／22.736秒。26題離線benchmark PREPARED_ONLY，model_calls=0；同語料／盲保留題仍固定SHA。原真模型26題測量原件SHA 6b1297c8f868347bd9b939b61f4591a7b081339b6b3de9d384952de7d631ec9b，baseline18／holdout8，模型匹配正例recall均1.0、negative分別3/3與4/4回空；只為固定合成研究證據，不當真實準確率、不當今日重跑模型。向量／融合／rerank既有研究沿用；本次未補整套獨立holdout各配置實跑，也不宣稱AC5完全通過。

CodeGraph實際query未回覆已取消，fallback rg來源核對。測試用原uv環境與tokenizer快取；沒有新下載、付費API或模型呼叫。正式Host／來源撤權實證及全配置holdout比較仍按原票AC；本批本機開發與雙審收件不自動改Jira整票Done、原母票3/26不動。

rollback：撤本批新測試與benchmark lazy import，不改knowledge.json；記憶體投影仍每次重建，非持久cache，建立中斷走原finally清空，Store不改。官方雙審待收件，未push／merge／deploy或改Jira。

## 補齊四配置保留題比較

同12筆可讀合成語料、固定18題及原8題holdout，沿既有probe以已快取bge-small-zh／bge-reranker-base、Haystack BM25／dense／RRF／rerank全配置離線實跑。原模型與fixture SHA均核對，HF offline且socket connect guard後無網路嘗試。首輪在holdout缺legacy_ids而停，根因為研究工具額外舊欄位相依；移除本批不比較的legacy_substring輸出，未改四配置參數／gold，再完整重跑26題成功。原probe與舊結果未覆寫。

baseline18題：BM25／RRF／rerank正例recall@3皆1.0，dense為0.9333；holdout8題四配置正例均1.0。全部排名器負例回空為0/3及0/4，不能把排名當可信判斷。原獨立匹配真模型測量分別3/3與4/4拒答，無新模型呼叫。這些只是固定人工合成比較，不外推真實公司準確率。

1442-token原段落實測word/passage split均未降到模型限長；tokenizer切成384/384/384/296並能還原原文位置。全probe RSS峰值2061090816 bytes，ranker load約1637ms，逐題各支線耗時、版本/來源映射見all-configs原件及摘要。取最低足夠BM25＋獨立可信匹配，未為研究把dense/RRF/rerank搬成新產品runtime。

## 審查狀態

Gemini固定候選獨立review收件中。Claude Code兩次自動核准拒絕，第二次已附Owner常態授權原文仍要求本批10檔向Claude的具體同意，未啟動CC；不得改其他入口或重新變造授權繞過。候選manifest見原workspace R1-CC/candidate-files.json；待Owner明示後才送CC，不把Gemini或Mainline自驗當雙審完成。這是平台核准阻擋，不是產品測試失敗。

## Repair1最新收件

Gemini R1對固定10檔回NEEDS_CHANGES：單側衝突仍可洩漏對立提案主責／裁決進度；owner callback與衝突版本讀取錯誤例外契約不一致；另指出HTTP測試斷言過寬。均在同輪Repair1處理：只有雙側可讀才查主責，單側A/B一律PARTIAL_VISIBILITY並移除提案ID／版本／記錄人；Host callback拋錯或非布林可讀結果與讀中衝突失配統一RetrievalRejected；HTTP驗空results/context/candidates、裁決未核准仍舊ID、核准後revision4及正文、原revision2正文／SUPERSEDED、封存前後404均不洩文。

修復commit a7eccfa29c7ec895c7545794ba835fea899b9633，候選10檔digest fba7dfd4c872bee25801eeb76ae871721f7610461bfe8824121fde5b0e825c23。最終166 tests PASS／23.072秒，git diff --check PASS。第一次機械套用因identities變數名差異停止，確認已寫部分後補齊，未重置Repair輪次；只在最後完整測試後固定候選。

修正版獨立審查尚無有效件：CC兩次自動核准拒絕；Gemini R1曾獲准執行，但R2同批同目的地仍遭平台拒絕，明示要求本批具體檔案與目的地的可信使用者同意。已停止外送，不能將曾允許、常態文件或Mainline自驗當作核准替代；未換模型／入口繞過。需Owner允許R2-candidate-files.json列出的10檔必要源碼／測試及合成驗證報告至官方CC＋Gemini，供同一版本獨立審查及同範圍修復複驗，才可續送。

本批選362／363的本機開發／比較／測試已交付，正式來源權限與身分環境仍按原票驗收；待獨立修正版審查，未擅標兩票Done、未改Jira或母票3/26。原工作區其他WIP保持。raw模型trace留原workspace，未收入本分支。測試／研究程序均退出、暫時環境連結清理；無常駐／排程／部署。
