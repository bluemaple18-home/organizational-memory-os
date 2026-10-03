# G6：Host 綁定與回顧方法接線

狀態：PARTIAL_PATCH_READY；G6-a 尚未修復、真 Host 多輪驗收受限於 429。
B2 不重開、B4 DEFERRED。證據：`.work/handoff/EMEM-G6-B-REPAIR-20261002.md`。

## 範圍與原始需求

依 Owner「繼續開發」承接 G6，對齊 CARD-WEEKLY-REVIEW-INTERVIEW：
有待辦時主動詢問，同意後讀到實際內容、提出問題、等待答案，不冒充使用者確認。
沿用 Runtime 授權、SessionState 精確 session 鍵及已打包的 weekly-review skill。

## 可驗收切片

1. 重播 startup／明確 resume／continue，分別記 hook payload、hook env、MCP env。
2. 只在證據支持時修 session 接線，不以 cwd、最新紀錄或模型參數替代 session identity。
3. 有待辦時提供可解析的已安裝方法文件路徑；無待辦不觸發；缺文件不阻塞 binding。
4. 真 Host 問答與本地測試分開列證據；未完成問答不得宣告 G6 完成。

## 邊界

不改 Runtime／Contract／support.rb／規格，不改正式 HOME 設定或正式 Store，
不新增 registry、authority、capture pipeline、指紋要求或 B4 分類推導。
選最小既有 hook → skill 路徑接線，不增加全域 skill 安裝／移除副作用。
若必要修正跨越此邊界，先回報。

## fff63da review 補正

核對後接受兩項 P2 與一項 P3。CLI help／history 與 INSTALL 同步既有 interview
必填及 presence 預設關閉的事實；不改 parser／Runtime 語意。
3c 新增五條必要指引存在性檢查、三條真 CLI 說明入口及兩條 INSTALL 範例檢查，manifest 同步。
固定文件檢查不代表 Host 模型遵從；真多輪驗收仍未完成。
舊探測文件保留為歷史證據，標明 fff63da 之後的狀態。

## 2026-10-03 續工

Owner 指定 A 467b8aa 交接，授權更正契約 evidence；M1／N1 修正版確認由 B 維護。
本機 2.1.288 重播後，continue 仍失敗；明確 resume ID 與單行程多輪成功讀方法、
取原文、提問、等待回答並整理。未開放關帳工具，故未確認前不提交的完整驗收仍未完成。
G6-a 根治受限於 Host 原生 ID 行為；支援邊界需 Owner 決定，未改 authority。
證據：`.work/handoff/EMEM-G6-NATIVE-FOLLOWUP-20261003.md`。
