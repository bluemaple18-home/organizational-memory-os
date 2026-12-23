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


## 公司 Host 與身分接線

SSP-362／363 的公司查用入口為 `bin/knowledge_server`，沿現有私有 CompanyStore 與相同 tokenizer。啟動讀取既有知識，核准與修訂仍由原知識入口處理。

```sh
product/company-knowledge/bin/knowledge_server --store /absolute/private/company-store --scope COMPANY --tokenizer /absolute/models/bge-small-zh/tokenizer.json
```

預設監聽 127.0.0.1。公司網路監聽明示 `--listen`、`--tls-cert`、`--tls-key`。Ctrl-C 停止服務，原件與查用回執保存在同一 Store。回退時停止此入口、切回前版程式並保留 Store。

`Authorization` 使用呼叫者的 Atlassian OAuth bearer。Host 核對固定公司 Jira site、`read:jira-work` 與 `read:jira-user` scope，再由本人 API 取得 active Atlassian accountId。帳號識別與公司 scope 由 Host 傳入 Store。既有個人端只有 read:jira-work 的授權，會收到 IDENTITY_SCOPE_REQUIRED，需要對公司登入接點完成本人讀取 scope 的授權。本服務不刷新或改寫個人憑證。

正常路由有 GET `/api/session`、GET `/retrieve?q=...`、GET `/knowledge/{id}?revision=2`、POST `/api/query` 與 GET `/api/usage-reference/{query_id}`。POST JSON 沿用 request_id、task_ref、query，可帶與 Host 相同的 scope。查用回執與精確引用由相同 OAuth accountId 隔離，重送保留回執並重新核對內容權限。

每次來源判定均由同一身分查 Jira。支援 `SSP-123#/fields/summary`、description 的原文定位及 `SSP-123#/comments/456/body` 的穩定留言 ID。留言獨立核可讀權限。缺少精確來源、未知來源或未支援定位維持拒絕，需沿既有 SourceAnchor 映射補齊。核准版本、歷史版本、目前來源及面向權限均重核，衝突各側分別核對。來源故障回 503，缺身分回 401，無權精確引用回 404。

本機整合驗收使用明示 authority fixture 與真 HTTP／Store，包含兩身分、撤權、封存、裁決與 SIGKILL 重啟。正式 Atlassian 帳號驗收仍以實際登入及來源撤權結果記錄。
