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
