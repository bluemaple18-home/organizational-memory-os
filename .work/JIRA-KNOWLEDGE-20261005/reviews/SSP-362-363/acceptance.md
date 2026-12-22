# SSP-362／363 本批施工與驗收

Owner要求再挑2～4張續作，本批選362檢索＋363一致性。沿既有Python Store／BM25／tokenizer／matching與既有工作台；不新建知識庫、身份authority、DB、writer或快取runtime。

已有核心與上一公司支線相同，未重做。將缺失的四組驗收測試、固定8盲保留題及benchmark納入支線；benchmark原頂層匯入後續366改善模組，已改只有明示改善驗證函式才lazy import，使362／363可獨立重跑，不將366模組搬入本批。

新增兩條真HTTP流程：未核准→核准→讀者可查／受限角色空→封存→冷重啟仍不回過期投影；另一條同一來源查詢→Owner可見A/B分歧與主責／讀者不洩B→裁決待核准→核准換現行→舊版本引用跨SIGKILL重啟保持。兩條均PASS／2.134秒，獨立Store／程序自清。

全分支165 tests PASS／22.736秒。26題離線benchmark PREPARED_ONLY，model_calls=0；同語料／盲保留題仍固定SHA。原真模型26題測量原件SHA 6b1297c8f868347bd9b939b61f4591a7b081339b6b3de9d384952de7d631ec9b，baseline18／holdout8，模型匹配正例recall均1.0、negative分別3/3與4/4回空；只為固定合成研究證據，不當真實準確率、不當今日重跑模型。向量／融合／rerank既有研究沿用；本次未補整套獨立holdout各配置實跑，也不宣稱AC5完全通過。

CodeGraph實際query未回覆已取消，fallback rg來源核對。測試用原uv環境與tokenizer快取；沒有新下載、付費API或模型呼叫。正式Host／來源撤權實證及全配置holdout比較仍按原票AC；本批本機開發與雙審收件不自動改Jira整票Done、原母票3/26不動。

rollback：撤本批新測試與benchmark lazy import，不改knowledge.json；記憶體投影仍每次重建，非持久cache，建立中斷走原finally清空，Store不改。官方雙審待收件，未push／merge／deploy或改Jira。
