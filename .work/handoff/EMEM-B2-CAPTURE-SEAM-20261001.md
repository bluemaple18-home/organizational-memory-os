# B2 capture｜提前施工與 A 線接縫需求

> 歷史 partial checkpoint：以下接點等待已解除。B2 於 `552d917` 通過 targeted review；最新狀態見 `EMEM-B2-TARGETED-REVIEW-20261002.md`。B4 維持 DEFERRED，不因 B2 通過而開工。

工作項狀態：IN_PROGRESS / BLOCKED_ON_A_SEAMS；不是 B2 ACCEPTED。

本次接線 checkpoint：APPROVE AS PARTIAL CHECKPOINT（2026-10-01，依 Owner 於本對話轉交的互審結果），可交 A 整合。

## 授權與範圍

Owner 已在本對話同意 B2 提前開始。撤銷 B1 → B2 的施工排序限制；B1 仍等 checkpoint-2，B4 仍等 B2 完整交付。support.rb 維持不可修改。

traces_to：雙線切分 §3 B2、§4.6；Evidence 可追溯、同一 Inbox#import／Runtime 治理路徑。

## 施工前查到的缺口（第 1 項已由本次接線修正）

1. Inbox#import 沒有 binding 參數，兩次 write_row 沒傳 MCP binding。
2. EvidenceSnapshot.capture 先於 Runtime#write_row，無授權也可能已存 snapshot；kind 缺失時甚至不進 write_row。
3. A 的 Runtime 授權方法仍是 private authorize!，沒有 capture 前置公開入口。B 不可改 Runtime，也不可用 send 呼叫 private、假裝 CLI、用 read_rows 取資料當寫入授權或自行重寫 ACL。
4. EvidenceSnapshot.capture 的 origin.capture_surface 固定 LOCAL_CLI_IMPORT，original_path 參與 assert_same_provenance!。每次隨機 Tempfile 會導致重試 SOURCE_CONFLICT，不能宣称一層 Tempfile 包裝就完成文字 capture。
5. 本次以 `.txt` 走真實 import 時，ResourceEvaluator 拒絕 `MemorySupportLink source_anchor_profile 未准入`；既有 PLAIN_TEXT_V1 不可當作已准入。改用 `.md` 既有 MARKDOWN_TEXT_V1 後接線正例通過。B2 需明確定義文字入口的來源 profile，不能新增契約外 profile 或冒充既有來源。

## B 本次可交付

- Inbox#import 加可選 binding（CLI 相容），傳遞到兩次既有 write_row。
- MCP import 在任何 snapshot 前要求 Runtime capture 授權入口；入口未交付則 INBOX_CAPTURE_AUTHORIZATION_UNAVAILABLE，fail closed。
- 測試缺入口、拒絕前置授權皆無 snapshot／row；以明示的測試替身驗證呼叫順序與 binding 轉送。替身測試不當成正式授權已實作證據。

## 請 A 確認／提供

- 建議公開接口：Runtime#authorize_capture!(surface:, binding:, owner_ref:, tenant_id:)。成功正常返回，拒絕 raise Runtime::Rejected；必須重用 A 的 authority，驗證 session 與 owner/tenant 適用範圍，不取回私密內容、不持久化捕捉內容。
- owner/tenant 應由 MCP server 的可信安裝資料取得，不能靠模型填入即授權。接口確切政策與錯碼由 A 提供；B 不新增第二份治理。
- 依本次互審交接，A 須提供文字與檔案共用的 capture source seam。需保留同一快照 pipeline、真實 MCP provenance、穩定 source identity、合法 profile、重試一致性、拒絕前零副作用；不改既有 CLI source-conflict 行為。
- 在接縫落定前不註冊 personal_memory_capture 工具；不把暫存檔冒充員工原始來源。

## B2 最終驗收（尚未完成）

真 MCP stdio 捕捉文字 → evidence snapshot → SupportLink → PROPOSED Candidate；合法重試無新增、binding／identity 拒絕無內容落盤、無 Record／acceptance 權威，CLI import 回歸。必要時由 A 更新 tool surface 契約，B 只消費。

## 本次驗證

- 3b：46 → 51/51 PASS，新增五項接線檢查。正例明確使用測試替身，尚無真 MCP capture tool。
- 3a：26/26 PASS。
- 3c：489/489 PASS，既有 B3／B5 與 CLI import 覆蓋維持。
- inbox.rb／conformance_3b.rb syntax 通過，git diff --check 通過。
- 修改僅 inbox.rb、conformance_3b.rb 與本交接文件；未修改 A 專屬檔案、未動 support.rb。
- B1 未開始，B4 尚待 B2 完整交付。
- 互審獨立重跑同組數字與 syntax／diff check 全通過；確認 binding 完整傳遞、拒絕時零 snapshot／row、無旁路 authority。正例替身僅證明接線，不代表正式授權。
- 解除 B2 blocker 必須同時有 A 的兩項 seam，以及真 MCP stdio capture／重試／拒絕路徑證據；本次部分核可不解除此條件。
