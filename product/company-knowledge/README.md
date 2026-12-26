# 公司知識庫 Python 開發支線

本次交付 SSP-360／SSP-355 的本機開發版本，保留既有審核工作台。公司產品只走 Python，使用 uv＋.venv。

```sh
uv sync --locked --project product/company-knowledge
product/company-knowledge/bin/knowledge_test_server 0 --review-workflow-demo
```

服務只監聽127.0.0.1，使用合成資料，15分鐘後自清；輸出本次服務URL。正常知識CLI為 product/company-knowledge/bin/knowledge。核准／退回可帶 --note；分類回饋走 classification-feedback 私有JSON，核准附回饋走 --input，與Store同一版本及回執。

驗收來源索引與官方 CC＋Gemini 同版 local GO 收件見 .work/JIRA-KNOWLEDGE-20261005/reviews/SSP-360-355-ACCEPTANCE-20261215.md。必要共用依賴一併版本化，其他票不因此視為完成；尚未交付的評估與改善模組未收入本支線。個人Python三個來源模組僅為同版producer測試的原樣依賴，未改其已交付功能。歷史Ruby基準fixture名稱保留，但測試只執行Python。

完整原workspace的266項測試已通過；本支線另外驗證本次產品／來源映射／HTTP審核範圍。檢索回歸需另備既有 bge-small-zh tokenizer快取，未將模型快取、.venv、原始公司資料、憑證或模型對話trace推送。

正式公司Host、真個人提交、正式KM寫入切換、乾淨發版與production仍未驗，release為NO_GO；此分支不是部署。

## 明示保留合成驗收資料

SSP-361開發分支可讓同一工作台跨程序重啟驗證提交及審核回執。先建立新的私有目錄，再以原入口指定；只接受本入口建立的合成Store，拒絕接管既有knowledge.json。

```sh
mkdir -m 700 /private/tmp/company-km-synthetic-example
product/company-knowledge/bin/knowledge_test_server 0 --store-directory /private/tmp/company-km-synthetic-example
```

仍只監聽127.0.0.1、15分鐘後停止。Ctrl-C退出保留該目錄；再次使用相同路徑即可恢復資料。不要與--review-workflow-demo併用，也不要填個人或正式公司Store。實際路徑若經symlink會拒絕；資料權限或內容無效時exit2並保留原檔。

本機重啟回歸已通過；已用官方CLI內建型號gpt-5.6-sol完成固定合成真模型整理，並驗平台核准／回讀／重啟留存；本切片已收官方CC＋Gemini同版local GO。正式公司網路／兩既有身分仍按整合範圍驗收。詳細收件見.work/JIRA-KNOWLEDGE-20261005/reviews/SSP-361-20261216/acceptance.md。

## SSP-362／363 檢索與一致性

本分支沿既有BM25、真正tokenizer、有界組包與獨立可信匹配。來源key／逐字可驗匹配與僅排名候選分開；匹配caller須提供可信可讀／資料用途判定。正式公司模式不因本機flag而放寬。

```sh
product/company-knowledge/.venv/bin/python -B -m unittest discover -s product/company-knowledge/python
product/company-knowledge/.venv/bin/python -B .work/JIRA-KNOWLEDGE-20261005/reviews/python-retrieval-benchmark-20261215.py --model gpt-5.6-sol --output /private/tmp/company-km-retrieval-offline
```

第二條預設只準備固定18＋8題合成benchmark，不呼叫模型；輸出目錄須是新目錄。需要原研究fixture與tokenizer快取，模型快取不納入Git。改善迴圈旗標屬後續SSP-366原工作，不納入本批支線驗收。

166項回歸含真HTTP衝突／換版／封存／冷重啟；單側衝突不洩對立主責或裁決進度，歷史引用仍按目前權限精確回讀。四配置同26題比較已完成，選最低足夠BM25＋匹配判讀。修正版已通過 Claude Code 與 Gemini 同版雙審，正式公司環境仍待驗收；詳細證據與限制見.work/JIRA-KNOWLEDGE-20261005/reviews/SSP-362-363/acceptance.md。


## 公司 CUA 身分與權限組接點

Owner 指定公司 CUA 提供身分與權限組，正式協定待工程師確認。目前使用假 CUA 資料驗正常公司 HTTP 查詢入口。公司 Host 接受可信啟動端明示注入 authority，呼叫端 JSON 只提供查詢，不能自填身分、權限組或擴大 scope。

CompanyHost 使用三個既有接點，authenticate 從可信登入回件取得 employee 身分，current 重核目前帳號狀態，readable_sources 依目前權限組核可讀來源。正式 adapter 由工程師接入。可讀面向、衝突側、歷史引用與結果回報沿同一 Store 與這些回呼處理。JiraAuthority 保留為既有來源 adapter，CompanyHost 不再預設以 Jira 登入。

公司 server 的 main(argv, authority=...) 使用同一 CompanyHandler、Store 與 tokenizer。未提供 CUA adapter 時，啟動在綁定連接埠及建立資料前回 exit 2。假 CUA 僅存在驗收程式，採 loopback 子程序與私有合成 Store。正常應用頁面與原審核工作台保留。

```sh
product/company-knowledge/.venv/bin/python -B -m unittest discover -s product/company-knowledge/python -p test_cua_permissions.py -v
```

同一查詢的假資料權限矩陣如下。

| 身分 | 權限組 | 可讀資料 |
| --- | --- | --- |
| 一般同仁 | staff | 共用 |
| 研發同仁 | staff、rd | 共用、研發 |
| 財務同仁 | staff、finance | 共用、財務 |
| 跨組同仁 | staff、rd、finance | 共用、研發、財務 |
| 無授權組同仁 | 空 | 空結果 |

驗收另覆蓋不得自填組別擴權、跨身分引用拒絕、權限組與來源撤權、SIGKILL重啟後仍重核、復權後同回執續用、限權面向及A／B衝突各側。停用帳號回401，CUA故障回503。這份假資料與正式CUA接線的交接範圍見原票驗收紀錄。

## 公司查用收件與評估接點

公司入口新增 `--check-only`，只驗已初始化的私有 Store、tokenizer、注入接點與容量，不綁定連接埠或改知識原件。正常啟動預設前景900秒，可用 `--max-seconds` 縮短；到期後在目前有界請求結束時停止接新件。模型 client 必須保留自己的 deadline，既有 CodexClient 會回收逾時子程序，未完成評估沿原 attempt 留存，不自動重呼。

啟動、每次請求前及原生服務週期都核對實際寫入卷，保留 `max(20 GiB, filesystem容量10%)` 並預扣 Store 原件／暫存與模型有界輸出。Store 預算預設16 MiB，`--max-store-bytes` 可明示調整；容量不足、超限或寫入卷改變時停止，原件保留、不清除其他專案資料。執行期間的 `GET /api/health` 須先通過 CUA，回可用狀態及評估模型是否設定，不回儲存路徑或知識內容。

假 CUA 驗收由既有可信測試程式注入，正式 adapter 留公司工程師接線。公司 NIC 監聽仍須 TLS；本批以目前機器的 NIC 上兩個獨立 TCP 請求驗兩個假身分，未冒稱兩台實體電腦。沒有安裝開機自啟或常駐排程，production 啟用另依實際部署驗收。

CUA Host 沿用同一 Store 的查詢／回覆識別。`POST /api/usage-report` 接受原 `report_id`／`cases` 格式；`GET /api/usage` 可帶單一 `status=PENDING` 或 `COMPLETE`。這兩個入口只處理 CUA 本人、Host 固定 scope 的案例，caller 不能指定身分或權限。初步進度仍待回報；同仁回報的已解決不代表實作證據已核驗。

Store 的 I/O 故障回 `503 SERVICE_UNAVAILABLE`，並保留 `outcome_unknown`。呼叫端須以原查詢、回報或評估識別重送對帳。評估收件已保存、模型結果尚未落盤時，同 attempt 只回原待處理收件，不能當成已評估，也不自動再叫模型；新嘗試仍須明示新識別。

本人查用清單保留原回執的知識識別、版本與來源中繼資料，供撤權後繼續回報；正文與模型資料仍依目前來源權限重核。來源權限服務部分故障也會阻斷模型呼叫，不以截短資料產生改善建議。`report_id`／`attempt_id` 沿原 Store 的全域去重契約，呼叫端應用 UUID 等唯一識別；不同人重用同一字串會拒絕，不會回傳別人的結果。

可信啟動程式可在 `knowledge_server.main` 注入 `evaluation_client`、`evaluation_model`、`evaluation_authorize(principal, request)` 三者，並使用原 CUA authority。用途接點須明確回 `True` 才能送模型。未設定時 `POST /api/usage-evaluation` 回 `503 EVALUATION_UNAVAILABLE`。設定後此入口只接受 `{ "attempt_id": "原操作識別", "query_id": "本人原查詢識別" }`，每次明示處理一案，沿用既有一次模型呼叫、重送不重呼、逐字引文及精確舊版驗證。模型與來源用途不由 HTTP JSON 控制，模型結果只形成待審建議。

`test_cua_usage.py` 以五種既有假 CUA 身分、真 HTTP 與合成模型驗回報／評估接線，不代表正式公司 CUA 或常駐部署完成。SSP-365 的 SSP-361 前置仍依原票驗收；個人端 SSP-359 不在本批重做。讀 Jira 沿用個人已交付的 Python 唯讀連線，不需為產品新增 MCP，該唯讀連線也不執行 Jira 寫入。
