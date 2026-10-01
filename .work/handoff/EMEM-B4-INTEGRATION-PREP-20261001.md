# B4 歷史比較｜接線準備與驗收案例

狀態：PREPARATION_COMPLETE / IMPLEMENTATION_NOT_STARTED / WAITING_FOR_B2。Owner 同意等待 A 期間整理接口、缺口與案例；B4 仍等 B2 完整交付。本文件不解除 checkpoint、不變更契約或檔案所有權。

準備文件互審：APPROVE AS PREPARATION（2026-10-01，依 Owner 於本對話轉交的 verdict）；不代表 B4 已實作或驗收。

基準：B `ed5171b`，開始時 worktree 乾淨。traces_to：雙線切分 B4、§6.4；`historical_comparison` 的分類由 evaluator 推導，weekly review 不相信 caller 自報分類。

## 1. 可直接重用的程式與實際驗證

- `scripts/lib/historical_comparison_derivation.rb`：單一分類器。
  - `historical_comparison_failure(run, material_dimensions)`：nil 表示結構檢查通過，否則回錯碼。
  - `compute_signals(run)`：由 hash／evidence 集合推導三個機械訊號。
  - `classify(run, dispositions)`：回 `{category:, disposition:}`；必須先跑 failure。
- 參數取自 `規格/v0.1/personal-harness-integration.yaml` 的 `historical_comparison.material_effect_dimensions`／`dispositions`，不得硬寫第二份分類規則。
- 既有 consumer：`scripts/validate_historical_comparison_contract.rb`、`scripts/validate_evidence_package_revision_contract.rb`；尚無產品 runtime consumer。
- 執行 `/opt/homebrew/opt/ruby@3.4/bin/ruby scripts/validate_historical_comparison_contract.rb`：exit 0，`PASS historical comparison contract validation (categories=5)`。既有 fixture 為 7 正例、15 負例；此結果只證明分類契約，非 B4 產品驗收。

## 2. 輸入來源與信任邊界

| run 欄位 | 產品接線時應從哪裡來 | 目前缺口 |
|---|---|---|
| prior_record_ref | 授權後的同一記憶 identity 歷史選取 | 缺 same-identity／有效版本選擇規則；查不到權限內歷史不等於全域不存在，不能由 caller 傳 nil 宣稱 UNSEEN |
| current_content_hash／prior_content_hash | 由選定版本的內容依固定 canonicalization 算出 | 需定義是 statement、結構化 content 或其他欄位的 hash；不能拿來源檔 hash 冒充同一語意內容 hash |
| current_evidence_refs／prior_evidence_refs | 解析既有 SupportLink／Evidence／SourceAnchor | evaluator 只驗 URN 形狀；產品仍須核實存在、owner/tenant、target、可用狀態及實際材料 |
| material_effect／contradicts_prior | 有出處的語意判斷，附理由與支持材料 | classifier 不做語意分析；caller bool＋合法 ref 本身不證明判斷成立 |
| material_effect_reasons／contradiction_reasons | 契約准入 dimension 與可核對判斷 | 現有檢查是非空＋allowlist；不等於材料支持該理由 |
| material_effect_evidence_refs／contradiction_evidence_refs | 上述判斷的具體材料引用 | 需解析與綁定，不接受憑空 URN |
| category／disposition | failure 通過後由 classify 產出 | caller 傳入只能作對照，不能作事實來源；不一致拒絕，不悄悄用不同結果關帳 |

未知的語意訊號不能擅自填 false；缺少可信判斷應停在待判斷、不得產生假完成 closeout。`NEEDS_HUMAN_DECISION` 目前只是建議的診斷語意，未獲准前不得加入 category／final_status enum；也不得拿 NEEDS_ORG_FOLLOWUP 代替。

## 3. 已核實的接線缺口

1. `ReviewLedger.build_done` 只查 category allowlist，然後把 caller 值寫入 payload，final_status 固定 NO_PROMOTION；沒有呼叫 evaluator。
2. `MCPServer::CloseoutTool` 直接呼叫 Runtime#commit_closeout，沒有經過 ReviewLedger。只修 build_done 仍有旁路，B4 必須由 A 在 Runtime 關帳邊界重算或核實比較結果；MCP／CLI 共用同一個結果驗證入口。
3. 安裝產物尚未配送分類器：Installer::GOVERNANCE_FILES、Contract 載入清單、`scripts/validate_packaged_governance_drift.rb` 的清單均未含 historical_comparison_derivation。只 require repo 的檔案會造成開發環境通過、standalone 缺檔。
4. 既有 Snapshot／SupportLink 可提供材料，但目前沒有完整的 prior identity resolver、比較 run builder、具來源的語意判斷接線。
5. 比較到關帳之間可能新增歷史或更正材料；需在提交時核對版本／digest，過時結果拒絕或重算。不要為此另建一套 DB、ledger 或生命週期。

## 4. 分類優先序與必要更正

沿用既有 evaluator 的順序：無 prior → UNSEEN；有矛盾 → CONTRADICTED；有新證據 → NEW_EVIDENCE（material effect 分兩種 disposition）；重大變更 → MATERIALLY_CHANGED；相同內容 → UNCHANGED。

契約明文允許「沒有新 evidence、同一材料重新審視後改變結論」。因此相同 hash／evidence 集合不能單獨證明 material_effect=false。實際離線 probe：相同 hash/ref、material_effect=true、reason=conclusion、附同一 evidence ref，failure=nil，分類為 MATERIALLY_CHANGED／CORRECTION_SUPERSESSION_PROPOSAL。這符合現有分類契約；該 probe 無真實材料，不能據此宣稱語意判斷成立。

研究報告所提相同材料反例應精確寫為「未有可核對重新判斷來源時，不接受 caller 自報變更」；不是禁止所有同材料重新判斷。

## 5. 待實作的驗收矩陣（以下未執行，不列 PASS）

| ID | 測試安排 | 期待結果 |
|---|---|---|
| B4-T01 | 同一 identity 的權限內歷史確實為空 | evaluator 推導 UNSEEN；不可由 caller nil 決定 |
| B4-T02 | 同版本內容／evidence，無待解語意判斷 | UNCHANGED／NO_RESEND |
| B4-T03 | 真實新增 evidence、判斷無 material effect | NEW_EVIDENCE／LOCAL_RECURRENCE_ONLY |
| B4-T04 | 真實新增 evidence、有可核對 material effect | NEW_EVIDENCE／EVIDENCE_UPDATE_REVISION |
| B4-T05 | 同材料重新審視、有效的判斷來源 | MATERIALLY_CHANGED；不得僅因 hash 相同拒絕 |
| B4-T06 | 有矛盾判斷且同時有新 evidence | CONTRADICTED 優先 |
| B4-T07 | caller 自填合法但錯誤 category | CLI 與真 MCP closeout 都拒絕；沒有 terminal row |
| B4-T08 | caller 假造 prior=nil／hash／evidence refs | 從 Store 重算；缺失、跨 owner/tenant 或不匹配引用拒絕 |
| B4-T09 | 合法形狀的 bool＋reason＋假 ref，或未有判斷來源 | 不得形成已完成比較；不以 false 補未知 |
| B4-T10 | content hash 變動、無新證據或解釋 | 維持 COMPARISON_HASH_CHANGED_WITHOUT_EXPLANATION |
| B4-T11 | 比較後 source/history 版本改變再關帳 | 提交拒絕／重算；無 stale terminal closeout |
| B4-T12 | 直接 MCP commit_closeout 繞過 ReviewLedger | 同一 Runtime 比較驗證仍生效 |
| B4-T13 | 刪除 repo 的 standalone 安裝環境 | 使用 packaged evaluator；缺檔 fail closed，不能回退 repo |
| B4-T14 | comparison payload 夾 lifecycle 欄位 | 原有 COMPARISON_FORBIDDEN_LIFECYCLE_FIELD；不升格、不接受 Candidate |
| B4-T15 | 缺 prior 權限／不可解析歷史、同內容不同 identity | 不洩漏他人內容、不將未知當 UNSEEN、不錯配歷史 |
| B4-T16 | NEEDS_ORG_FOLLOWUP、週期項目集合、catch-up、重試 | 保留原契約行為；不因新分類器偷渡公司升格或放寬關帳 |

## 6. 接線順序與跨線需求

1. 維持 B2 完整交付後才開始 B4 的依賴。
2. 先與 A 鎖 same-identity／hash 材料／語意判斷來源／提交時驗證接口，不猜契約。
3. A 所有權：Contract、Runtime、規格。需 A 提供 evaluator adapter、關帳結果驗證 seam、必要契約澄清。
4. Installer、governance 配送與 root drift validator 未列 B 可改清單，實作前由 Mainline 明確分派單一 writer；建議 A 管配送／adapter，B 消費。此為交接需求，尚未授權修改。
5. B 既有範圍：ReviewLedger／CLI／MCP／queue／3b／3c／Skill，接可信 inputs 與共用 adapter；不複製分類演算法。
6. 先重播既有 validator，再驗真 Store＋CLI＋MCP＋standalone；最後才聲稱 B4 完成。A/B 整合時保留 manifest 要求、更新 check 清單，不降低覆蓋。

本輪交付僅此準備文件；產品碼／契約／測試未修改。沒有採用外部框架或執行外部程式。

## 7. 互審核可與實作前資料契約裁決

- reviewer 核對 classifier、ReviewLedger、MCP→Runtime 旁路、配送缺口與 16 項案例，未發現準備文件的阻塞問題。
- reviewer 實跑 historical comparison validator：PASS（categories=5）；packaged governance drift gate：PASS（9 files byte-identical），並確認 packaged classifier 尚不存在。這只驗既有九檔，不是 B4 已配送證據。
- **A 必須先裁決**：目前 `item_dispositions` 為封閉形狀，只含 category／record／promotion refs，不能直接塞入 semantic judgment 來源。Runtime 要完全從 Store 重建 comparison run，或新增受契約約束的 substantiation seam，須由 A 鎖定。
- 不得讓 MCP 傳裸 bool／URN 自證；B 不擴 item_dispositions schema、不另建 authority。資料契約裁決與 B2 完整交付皆為 B4 實作前置。
- 核可範圍只含本準備文件；產品碼、契約、測試均無變更。
