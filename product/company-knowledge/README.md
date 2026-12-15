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
