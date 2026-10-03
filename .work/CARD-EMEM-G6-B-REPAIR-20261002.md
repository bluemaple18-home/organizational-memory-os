# G6：Host 綁定與回顧方法接線

狀態：REGISTRATION_ENTRY_PATCH_READY / HOST_E2E_NOT_ACCEPTED；G6-a 尚未根治。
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
初次切片只接既有 hook → skill 路徑；Owner 再次指定 G6-b 後，續做既有 Installer
中的 Claude Code 原生 skill 註冊生命週期。實測只用合成 HOME，不安裝到正式 HOME。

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

## 續工切片：原生 skill 註冊與最終確認

- 目標：Claude Code 能從原生 skills 位置發現已交付方法；真問答確認後產生可讀回的關帳。
- why_not_less：hook 的路徑提示不能證明原生 skill 已註冊；只讀探測不能證明關帳流程。
- why_not_more：沿用 Installer 與 current 指標；不加 registry、第二套 writer 或 session fallback。
- do_not_absorb：不接 B4、不升級權限、不碰正式 HOME、不自行接受 continue 的產品限制。
- Worker 唯一寫入：installer.rb、新增 test/g6_skill_registration.rb；主線只寫此卡、探測與交付證據。
- 原生 symlink 指向 current/skills/weekly-review；碰到非本產品路徑須拒絕且保留，不覆寫。
- 驗收：首次安裝、重裝、升級、回退、注入失敗、移除與外來檔案衝突；兩名獨立 Reviewer 驗證副作用。
- 失敗面：新增 alias 後失敗須撤銷新 alias；既有 alias 不得刪除；回退跟隨 current；移除只動自己建立的精確連結。
- 問答探測：合成資料／隔離 Store，開放必要工具；確認前後分別檢查關帳與 interview；不得以工具不可用冒充等待確認。

## 2026-10-04 收尾

原生註冊與方法／CLI 同版本路徑已修，新增 32＋3 tests 並掛入 3c。
3a 164/164、3b 87/87、3c 508/508、upstream 4/4；獨立方法 review 的引號 P2 已關閉。
真 Host 可發現 skill、邀請、問答、等待；最後保存仍因腳架 exact path 白名單不匹配而未驗過。
依同類失敗停止規則不再重播；不標記 G6 完成、不等 A、不要求 Owner 決定技術映射。
交付：`.work/handoff/EMEM-G6-REGISTRATION-CHECKPOINT-20261004.md`，含未完成項與下一步。
