# EMEM｜A／B 線既有實作與可重用來源研究

**研究日期**：2026-10-01（Asia/Taipei）  
**研究狀態**：已核對 A/B 票、EMEM 產品 repo、ai-core 與部分外部 source；A/B 工作者仍在施工，§2 初次快照已變動，最新狀態見 §7。外部來源依「原始碼／schema」「專案文件」「README」分級。部分 GitHub source tree 無法取得，外部 Git commit pin 與實機簽章未驗證。未執行外部程式或測試。  
**決策狀態**：RESEARCH_ONLY；不代表 A／B GO、不改所有權、不採用任何新依賴。

## 1. 結論摘要

| 問題 | 結論 |
|---|---|
| 可直接沿用 | B2 的 `Inbox.import`／`EvidenceSnapshot.capture`／`Runtime.write_row` 管線；B4 的 `HistoricalComparisonDerivation`；B3/B5 在 B worktree `9aef252` 已 APPROVE。A1/A2 在 A worktree 已有止血變更，但其 re-review 明列 A3/A4 前 Record 仍可偽造。外部 Git 的 Secretive 有可參考的 Secure Enclave 生物辨識私鑰建立與簽章原始碼。 |
| 需薄接線 | B1 已有 Runtime `read_rows` 在 store access 前呼叫 `authorize!`，MCP 也已呼叫 `read_rows`；欠的是受授權內容 projection 和 MCP 回傳內容。B2 可接既有 import，但必須先補 capture 前授權。B4 可接既有分類器，但須有可信 run 與語意判斷來源。B3/B5 已在 B worktree 完成並核可，未整合主線。 |
| 確實要新寫 | A5 可驗證的 VerificationReceipt issuance；A6 Human Authority Provider／Personal Acceptance issuance（需先定案）；A3 的 receipt 解析、subject/owner/tenant 綁定和防重放；A4 唯一 Record materializer；B1 Runtime 內容輸出 API/欄位 projection（可延伸現有授權 read path）；B1/B2 MCP tool response/wrapper。 |
| ai-core 可沿用 | ai-core 已有 candidate intake、review queue、canonical import gate、內容 hash 與 replay fence 的實際程式及測試；可沿用其邊界與反例，A4 可對照 import gate 的 snapshot/commit/rollback 設計。**不能直接把 ai-core 的 `approval_id`／`reviewer` 當真人同意**，也不能把 visible-thread SQLite authority 搬成 EMEM 第二套資料庫。詳 §2.1。 |
| 外部研究要點 | 先用本產品及 ai-core 現有 seam；外部只補缺口。Apple LocalAuthentication 是 OS 管理的使用者認證提示與結果，不會自行證明「此人看過且同意這個 Candidate／action」；code signing 驗證程式碼身分，不驗證人的意圖。 |

**最小吸收建議**：不新增 authority/runtime/DB/ledger，也不引入第三方依賴。B 線優先呼叫 A 定義的 seam、`Inbox.import`、`HistoricalComparisonDerivation`；A 線保留現有 SQLite/Runtime/evaluator，只補 issuance、驗證和唯一寫入入口。Human Authority 在現有 E 方案未裁決前維持 fail closed。

## 2. 搜尋基線、來源與限制

| 對象 | HEAD／狀態 | 證據限制 |
|---|---|---|
| Main | `e85b0fb595be6613cc7890b02e0845df5978aa95` | 主線 working tree 有使用者既存修改：`CLAUDE.md`、新研究票及多個未追蹤文件／輸出；本研究未碰觸。 |
| A（初次快照） | `/Users/matt/Documents/ChatGPT/知識庫-emem-a`，`1307615f9bc4406165d84060baa75509c79fb5a5`，分支 `cc/emem-a-write-authority`，當時 status 無改動 | **歷史快照，不是目前 HEAD**；目前施工狀態見 §7。 |
| B（初次快照） | `/Users/matt/Documents/ChatGPT/知識庫-emem-b`，`9aef252c964c1db81c7d27aeb030bac81e661ab6`，分支 `codex/emem-b-read-surface`，當時 status 無改動 | B3/B5 checkpoint commit；**目前有 B2 未提交施工**，見 §7。B worktree 不能冒充 main 已交付。 |
| ai-core | `/Users/matt/ai-core`，`c4b97b6a583b108679f9412c79eb53c7c9086eb2`，main；兩個不相關未追蹤 `.work` 目錄 | 此來源在前版**漏查**，本次補 source、consumer、tests 與適用邊界；ai-core 與 EMEM 為不同產品資料契約。 |
| CodeGraph | main 的 `.codegraph/` 存在，執行 `codegraph_explore` 查 personal memory runtime/MCP/inbox/evaluator | 取得來源與 caller 摘要；索引未提供可靠的歷史版本索引。 |
| Git history | main `git log --all`，並檢查 `2ed2705` 原始待辦文件 | 只對列出的檔案與命中提交；不是全 repo 二進位／所有外部 worktree 的窮盡歷史搜尋。 |
| Context map | `config/devflow_context_map.tsv` 在 main checkout 不存在；全 repo 僅 `.codegraph/codegraph.db*` 等資料庫命中時排除二進位 | Lite bootstrap 指定路徑缺失，無法依該 map 擴充讀取。 |

搜尋包含票列 handoff、historical evaluator、Runtime、MCP、Inbox、EvidenceSnapshot、resource evaluator、conformance 3a/3b/3c、兩份治理契約副本及 fixtures。檔名／enum／正負 fixture 只當存在性證據；下表另外標出是否有 runtime consumer。未命中只表示在上述檢查範圍內未找到。

### 2.1 補正：先查現成 ai-core，而非先挑外部 Git

前版外部研究的搜尋順序錯誤：只盤點 EMEM 產品 repo，**漏查同機 `/Users/matt/ai-core`**。此處補查 ai-core `main` HEAD `c4b97b6a583b108679f9412c79eb53c7c9086eb2`（只見兩個不相關未追蹤工作目錄；下列原始檔未修改）。以下均為 source 與 test **靜態檢視**，未執行測試；ai-core 的規則亦明定 `memory_store` 只產生 candidate、canonical promotion 須另走 import gate。

| ai-core 現成 source／test | 實際功能與 consumer | 對 A／B 的裁決 |
|---|---|---|
| `<ai-core>/scripts/memory_store.sh`；`tests/test_canonical_memory_writer_authority.py` | event intake 產生 `ai_core.memory.v2`、`memory_stage=candidate` 與 source hash/request/project refs；測試檢查 canonical destination 在 import 前不存在。 | **A4 直接沿用概念與反例**，省掉 candidate≠canonical 的規則探索；但 EMEM 已有 `Inbox.import`/Candidate，**不接入第二個 JSONL intake**。 |
| `<ai-core>/skills/global-memory-system/scripts/canonical_import_gate.py`：`plan_snapshot`、`approval_id`、`import_overlay`、`destination_lock`、`commit_destination_transaction`、`rollback`；`tests/test_canonical_import_gate.py`、`tests/test_canonical_memory_writer_authority.py` | 對**同一次 source bytes**算 hash/eligibility/approval id，鎖 destination，比對目前 snapshot，去重寫 canonical overlay，記交易並能 rollback；現役 consumer 為 ai-core 的 canonical memory JSONL，`README.md`/`rules/03-memory-protocol.md` 有 CLI 路徑，測試涵蓋 source 改動、錯 approval id、無 reviewer、拒絕不寫 destination/ledger。 | **A4 的最強內部參考**：EMEM 可沿用「同一次 snapshot→判資格→單一寫入→失敗回退」的實作結構與驗收例，在現有 Ruby Runtime/SQLite 補接；**不能直接 import Python gate**，因它的 destination 是 ai-core JSONL 且沒有 EMEM candidate/owner/tenant/receipt contract。尤其 `approval_id` 由 source hash 確定計算、`approved_by` 只要求非空，**不能當 A6 人類簽發**。 |
| `<ai-core>/skills/global-memory-system/scripts/memory_review_queue.py`：`review_id`、`decide`、`export_approved`；`tests/test_memory_review_queue.py` | 以 source content hash/line/event 給 review id，記 approved/rejected；`--reviewer` 是 caller text，預設甚至是 `codex`。 | **A4 只參考 review queue UX/資料流；A6 明確退選為 authority**。模型可自填 reviewer，沒有真人身分、簽章、candidate-action consent。 |
| `<ai-core>/scripts/control_plane_authority_store.py`：`ensure_review_candidate_authority_schema`、`append_review_candidate_authority`、`latest_review_candidate_authority`；`tests/test_control_plane_authority_store.py` | SQLite 不可變 trigger、generation/parent candidate SHA、canonical JSON digest、idempotent replay/衝突拒絕；測試有偽 receipt digest、replay、orphan 等反例。但 `AUTHORITY_SCOPE=VISIBLE_THREAD_LIFECYCLE`，writer 是 review/repair thread 角色。 | **A3/A4 可沿用 digest/lineage/replay 的設計與反例**；不能把該 DB/table/token 跨 scope 當 EMEM 驗證 receipt，也無真人同意。優先在 EMEM 既有 SQLite 補相同必要不變量。 |
| `<ai-core>/scripts/memory_recall_engine.py`：`iter_jsonl_candidates`、`search`；`tests/test_memory_recall_engine.py`、`tests/test_memory_retrieval_policy.py` | ai-core canonical/index 的唯讀召回與排序；`rules/03-memory-protocol.md` 禁 candidate/review 在正式 recall 出現。 | **B1 的信任層級反例可用**；EMEM 已有 `Runtime#read_rows` 先授權 seam，不能用 ai-core JSONL recall 取代 owner/tenant ACL 或 MCP content projection。 |
| `<ai-core>/scripts/memory_filter.py`：`infer_action`；`tests/test_memory_filter.py` | content signature 變了則 `re_evaluate`，舊決策命中則 skip/重審；這是重複提案篩選，並非歷史語意比較。 | **B4 可沿用「內容變了須重評」反例**；不取代現有 `HistoricalComparisonDerivation`，也不產生可信 `material_effect`/`contradicts_prior`。 |

**ai-core first 裁決**：A4 的 snapshot/transaction/rollback 模式、A3 的 hash/lineage/replay 反例、candidate 與 canonical 分層及 B1 的召回信任層級，在自家 source 已經具體可查；先交給 A/B 對照現有 Runtime/SQLite 做薄接線。**真正仍無可直接搬用的功能**是 A5 EMEM VerificationReceipt issuer、A6 綁定指定 Candidate/action 的真人核准、A3 對該 receipt 的主體驗證、B2 capture 前 trusted binding，以及 B4 從 EMEM records/evidence 形成可信 run。外部 Git 只對這些缺口作補充，不應蓋過 ai-core。

## 3. A1～A6、A-seam、B1～B5 對照

| 項目 | 現有來源與實際 consumer | 測試／歷史證據 | 分類與最少剩餘工作 | 線／風險 |
|---|---|---|---|---|
| A1 generic Record write 封鎖 | Main `write_row` 可寫 Record；A worktree `70c155a` 已讓 generic `write_row` 拒絕，但 `write_row_via(via: MATERIALIZER_VIA)` 可由 caller 自填。resource evaluator 仍只驗形狀。 | A 的 `.work/handoff/EMEM-A1-A2-REPAIR-01-REREVIEW-20261001.md` 明列此限制、3a 32/32 與 checkpoint-1 未到；本研究未重跑。 | **A 已做局部止血，仍待 A3/A4**：不重寫 A1；唯一 Record 防偽不可據此宣告完成。 | A；任何 MCP/CLI 共用 writer 都要被拒絕。 |
| A2 偽造範本退休 | A worktree 的 `record_body` 已改成必填兩份 receipt，`FORGED_*` 常數讓測試明示假資料；舊 positive 行為仍有具名已知缺口檢查。 | 同上 A re-review，明列 3a 26→30→32 與 `present?` 四處；這是交付方證據，未被本研究重跑。 | **沿用 A 現有 repair，待 A3 翻面**；不得再寫第二套 fixture。 | A；checkpoint-1 尚未到。 |
| A3 receipt 驗證 | `product/personal-memory/governance/scripts/lib/personal_memory_resource_evaluator.rb` 目前在 Candidate/Record 僅檢查 receipt ref 非空（`present?`），不解析、不查主體、不防重放。 | 3a 偽造 receipt ref 僅在 test support 出現；現有正例證明弱檢查可放行。 | **需新增實作**：解析 receipt，驗 candidate、owner、tenant、用途及唯一消費／重放；以現有 evaluator 作規則入口的可能性需 A 確認，避免 evaluator 同時扮演 runtime authority。 | A；字串形狀與簽章有效都不足以證明同意。 |
| A4 唯一 Record materializer | 現有 Runtime 可寫列，未找到專用 materializer。既有 Record fixture 可直接建 Record，因此存在替代路徑。 | handoff 的原始碼層唯一入口驗收；未找到 production materializer consumer。 | **需新增實作**：一個檢查 Candidate/兩種 receipt 並透過既有 Store 寫入的唯一路徑；關閉其他 writer。 | A；勿另建第二 Store 或 lifecycle。 |
| A5 Verification issuance | 搜尋 repo 主線、治理副本、規格及 conformance：找到 `verification_receipt_ref` 欄位與非空驗證，未找到 production `VerificationReceipt` issuer/parser。 | 3a 偽造字串是相反證據；契約／negative fixtures 不是 producer。 | **需新增實作**：verification 的實際判定、receipt 建立及綁定資料；保留既有 Runtime/SQLite。 | A；receipt 只能證明 evaluator 對明確輸入的結果。 |
| A6 Personal Acceptance／human provider | `CARD-HUMAN-ONLY-CLOSEOUT-AUTHORITY` 與 research handoff 已比較 A/B/C/D；同 shell 的 AI 可呼叫 CLI，CLI-only token 不構成隔離。未找到能把 OS biometric 結果綁到 Candidate/action 的現成 repo provider。 | E 方案研究指出 Host binding `_meta.threadId` 是現有能證明非模型自報的欄位形狀，但它代表 thread context，不代表人的互動／同意。 | **需新增實作／決策未定**：依 E 決策建立一個 provider；A6 consumer 與 closeout 共用底層 provider，但分開 action/schema/policy。定案前 fail closed。 | A；不可新增自報 flag/PIN。 |
| A-seam / B1 授權讀取 | `Runtime#read_rows(surface:, binding:)` 明確先 `authorize!` 再 `store.rows`；MCP `ReadTool` 先檢查 session binding，再呼叫此方法。回傳目前只投影 `kind`/`row_id`。 | CodeGraph caller 摘要與原始碼都可見 MCP→`read_rows`；Runtime 方法註解明示 permission_before_retrieval；既有 runtime/conformance 證據須在 A/B checkpoint 確認，本文未重跑。 | **授權 seam 已可直接沿用；內容 projection 需薄擴充**：在 Runtime 受控路徑回傳內容（或安全語意欄位），保證仍先 authorize；MCP 不做 ACL。 | A 可需改 Runtime API，B 消費；不得在 MCP 複製 ACL。 |
| B1 read 回內容 | MCP `ReadTool` 已檢查 trusted session binding 並呼叫 `runtime.read_rows(surface:, binding:)`，當前 response 僅回 `kind`/`row_id`。 | Runtime call path 有明確授權先行；此證據不表示內容已可讀，也不證明 owner/scope 過濾能暴露所有內容。 | **既有授權接線可沿用；需新增內容輸出與 mapping**：確認授權政策允許的內容範圍，由 Runtime 投影，MCP 只序列化。 | A 提供 Runtime 內容 seam，B 消費；需 checkpoint 協作。 |
| B2 capture | `product/personal-memory/lib/omos/inbox.rb` `Inbox.import(runtime, store_path, source_path, memory_kind:, owner_ref:, tenant_id:, surface:, now:)`：先 `validate_identity!`、檢查 kind，再 `EvidenceSnapshot.capture`；digest 後依序寫 `MemorySupportLink` 與 `PersonalMemoryCandidate`，採穩定 idempotency key。CLI `cmd_import` 是現有 consumer。 | CodeGraph 摘要：`import` 一個 CLI caller；source 顯示 Runtime 授權在 snapshot 後，故僅看 shape 拒絕碼不足以證明無副作用。未執行程式。 | **重用核心＋補 pre-capture 授權 seam 和薄 MCP wrapper**：文字轉既有 `.txt/.md` import 入口，先驗 trusted binding，拒絕時不留下檔案。 | B 與 A 協作；不得自建 snapshot/candidate pipeline。 |
| B3 MEMORY_KINDS | Main `Inbox::MEMORY_KINDS` 有硬編常數。B `9aef252` 的 `inbox.rb` 已改取契約 `memory_kinds_phase_1`／`not_long_lived_memory_by_default`，不保留第二份清單。 | `.work/handoff/EMEM-B3-B5-CHECKPOINT-20261001.md` 記錄 Owner 互審 APPROVE、repair 後 3c 489/489；本研究未重跑。 | **B 已核可，直接沿用**；main 未整合前不要重寫。 | B；契約由 A 擁有。 |
| B4 historical comparison | `scripts/lib/historical_comparison_derivation.rb` 有 `compute_signals`（prior/current hash、evidence refs）、fail-closed `historical_comparison_failure` 及 `classify` 優先序。能推導 UNSEEN/CONTRADICTED/NEW_EVIDENCE/MATERIALLY_CHANGED/UNCHANGED；但 `material_effect`/`contradicts_prior` 仍是 run 中的判斷輸入。`scripts/validate_historical_comparison_contract.rb` 是 consumer，B4 closeout 尚待接線。 | 同目錄註解記載已抽自 SSP-323/324 共用實作，repair-01/02 封堵理由與行為保持要求；positive/negative historical fixtures 存在。這證明 evaluator 不只是 enum，但不證明語意判斷可信；本研究未執行 validator。 | **重用分類器＋新建可信 run/材料解析接線**：從既有 Record/Link/evidence 形成 primitive run，呼叫 failure 再 classify；caller 自報分類要拒絕，語意 bool 須另有可核來源。 | B；不複製分類規則，也不宣稱 evaluator 已完成語意比較。 |
| B5 review due 輸出 | Main 只印 8 碼前綴。B `9aef252` 的 queue item 帶出 Candidate 摘錄，CLI 顯示安全轉義摘錄與完整 URN；scheduled trigger 僅顯示 marker/週次/數量。 | 同 B3 checkpoint，記錄 P1 schedule.log 內容外洩修復與 P2 終端控制字元修復，狀態 APPROVE；本研究未重跑。 | **B 已核可，直接沿用**；不重寫。 | B；不把摘要做成內容讀取旁路。 |

### 3.1 B2／B4 兩個需帶回的精確接線風險

**B2：授權失敗前的檔案副作用。** `Inbox.import` 的順序是 identity/kind 形狀檢查 → `EvidenceSnapshot.capture` 寫入 `evidence/<sha256>/raw.bin`、`envelope.json` → `runtime.write_row`。真正的 `Runtime#authorize!` 是 `write_row` 第一層，而它在 snapshot **之後**；因此 MCP 若只在 tool 層檢查 binding 非空、直接呼叫 `Inbox.import`，非法但非空的 binding 可能在 Runtime 拒絕前留下檔案。`validate_identity!` 只驗 ref/tenant 形狀，不能代替 trusted binding 授權。B 線需與 A 的授權 API 協作，把完整授權檢查移到 capture 前；`EvidenceSnapshot.capture` 的既有臨時目錄／rename 邏輯可沿用。文字 MCP 入口要先決定如何把內容轉成 `Inbox.import` 可接收的 `.txt/.md` 檔案且於拒絕／例外時清理；不能另造第二套 snapshot。反例：錯誤 binding 的 capture 請求後，SQLite 與 evidence 目錄都零變化。

**B4：現成 evaluator 的 ceiling。** `HistoricalComparisonDerivation.compute_signals` 確實從 prior/current hash 與 evidence refs 算出 `identical_to_prior`／`has_new_evidence`；`historical_comparison_failure` 檢查必填、型別、URN、受允許 dimension/evidence refs，`classify` 再按優先序推導 category。可是 `material_effect` 與 `contradicts_prior` 仍取自 `run` 的布林值；valid reason/ref 只證明**形狀與引用聲明**，本身不證明語意真的重大變更或矛盾。B4 可以沿用分類器，但還須把 primitive run 從可信 store/history 建立、驗 evidence refs 可解析及內容支持該判斷；若語意判斷目前只能由人做，需明確標 `NEEDS_HUMAN_DECISION`，不能接受 caller 自報 bool+ref 即作為已比對完成。反例：相同 prior/current hash、相同 evidence set，caller 自報 material_effect=true 但沒有對應可核的新材料，不能得到完成的 `MATERIALLY_CHANGED` closeout。

### 各項可省與仍需新寫

- A1–A4：省掉新 Store、通用 evaluator、Record schema；A worktree 已做 generic writer deny rule 和具名反例；仍需 receipt resolver/binding/replay guard、專用 materializer，並關閉可自填 `via` 的缺口。
- A5–A6：省掉第二套持久層與 closeout 專用 provider；仍需合法 issuance。A6 的人類授權信任邊界屬待裁決，不可用 OS success boolean 代替。
- A-seam/B1：省掉第二份 ACL 和 read authorization call path（`read_rows` 已先 authorize 再取 rows）；仍需 Runtime 安全內容 projection、MCP response mapping，並驗證內容級 visibility policy。
- B2：可省掉整條 capture pipeline；仍需 pre-capture 授權、文字轉 import 入口、MCP tool definition、trusted binding 映射及拒絕時的副作用清理。
- B3：B worktree 已完成契約取值與行為驗證；省掉重寫，僅剩分支整合決策。
- B4：可省掉第二套 historical 分類器；仍需把既有 Record/Link 算成可信 primitive inputs、解析 evidence refs、提供 material-effect/contradiction 的可核語意來源，並在 closeout 消費結果。
- B5：B worktree 已完成語意摘錄、轉義與排程輸出隔離並取得 APPROVE；僅剩分支整合決策。

不估算工時或節省比例；目前證據只支持明確列出可避免的重複模組。

## 4. Human Authority：平台能證明與不能證明

| 原語／來源 | 可證明 | 不能單獨證明 | 最小使用邊界 |
|---|---|---|---|
| Apple LocalAuthentication `LAContext.evaluatePolicy` | OS framework 回傳指定 policy evaluation 成功/失敗；系統處理認證互動。 | 某自然人身份、該人讀懂 prompt、prompt 指向精確 Candidate/action、不可重放、同 UID 惡意程序不能代呼叫。Apple 文件描述結果為認證 policy 成敗，並非交易內容簽署。 | 若日後採用，只當本機 user-presence/authentication adapter；prompt 顯示 Candidate/action 摘要，receipt 還要綁 digest、subject、owner/tenant、action、nonce/expiry，且 trust boundary 需 OS 隔離確認。 |
| Apple Code Signing Services / `SecCodeCheckValidity` | 程式碼簽章與指定 requirement 的程式身分／完整性有效。 | 執行者是人、使用者同意、某一 action 曾被確認。 | 可限制 provider/helper 程式身分；不得聲稱是 consent。 |
| `_meta.threadId` Host binding（本 repo） | Host 提供而非 tool arguments 的 thread context，可防模型在該欄位自填。 | 人類在場、外部 caller 不能偽造、shell 路徑同樣受控。 | 只當 context binding；不能充當 authority receipt。 |

**威脅界線必須先選**：若目標只防模型/tool caller 自填欄位，Host-side approval callback + out-of-band trusted metadata 可能是合理 seam；若目標包含防同 UID 程序，CLI/stdio MCP 與可由同 UID 呼叫的 biometric prompt 本身不足，須有 OS-enforced process boundary／不可由 caller 代簽通道。現有 E 研究沒有證明 macOS/Linux/Windows 共通的這種 provider，故不建議現在吸收跨平台套件。

## 5. 外部官方來源與採用限制

查閱日期均為 2026-10-01。Apple 官方文件是平台 API 文件，並非可複製進 repo 的開源實作；不新增依賴、不下載或執行程式。

| 官方原始來源 | 版本／授權／限制 | 候選結論（why_not_less / why_not_more / do_not_absorb） |
|---|---|---|
| [Apple LocalAuthentication — LAContext](https://developer.apple.com/documentation/localauthentication/lacontext)；[evaluatePolicy](https://developer.apple.com/documentation/localauthentication/lacontext/evaluatepolicy%28_%3Alocalizedreason%3Areply%3A%29) | 線上 API 文件，文件未標示可再散布的開源授權；Apple SDK、支援裝置與互動由 OS 決定。`evaluatePolicy` 非同步回傳 bool/error，reason 是呼叫端提供文字。靜態查閱，未實測。 | **參考 provider 原語，不直接採用**。why_not_less：單純 bool 不綁 action/Candidate。why_not_more：引入一個平台 API 仍不足以解決同 UID caller 與 consent 意義。do_not_absorb：不要將 biometric success 當 acceptance，也不要新增只為此 API 的第二 authority layer。 |
| [Apple LocalAuthentication overview](https://developer.apple.com/documentation/localauthentication) | 官方說明 OS/Secure Enclave 管理身份認證，應用只取得成功/失敗結果；同上文件授權限制。靜態查閱。 | 支持「原語只有認證結果」的邊界判定；不構成 EMEM receipt schema。why_not_less：需要實際理解可得到哪些證據。why_not_more：overview 不是 transaction consent protocol。do_not_absorb：不把 Secure Enclave 宣傳描述延伸成 Candidate 簽署。 |
| [Apple Code Signing Services](https://developer.apple.com/documentation/security/code-signing-services)；[`SecCodeCheckValidity`](https://developer.apple.com/documentation/security/seccodecheckvalidity%28_%3A_%3A_%3A%29) | macOS Security API；SDK/platform-specific。官方文件未提供可直接 vendoring 的開源授權。靜態查閱。 | 可做 helper binary identity check；why_not_less：同 UID/替換 helper 的威脅需明確驗簽。why_not_more：程式身分不等於 human intent。do_not_absorb：不以簽章當授權 receipt。 |
| Apple LocalAuthentication `LARight`／`LARightStore`（官方 API 索引可見） | OS 對受保護資源/right 的授權抽象，平台可用性需實機及 deployment target 核對；本輪未檢視完整 sample/API lifecycle。 | 僅列為需後續研究的原語，不推薦進本輪。why_not_less：可能比裸 biometric prompt 更接近 operation gating。why_not_more：尚未證明可把 EMEM subject/action/receipt 與本 repo Host 整合，亦不明跨平台。do_not_absorb：不因 API 存在便另建 rights store。 |

### 5.1 直接查開源 Git 原始碼：A5/A6/A3 的可取部分

這一節是對最初只查 Apple API 文件的補正。查閱日 2026-10-01。以下連結均是專案自己的 GitHub repo／原始檔／LICENSE，**不是搜尋摘要**；所有候選是靜態研究，尚未 clone、build、執行或移植。GitHub Git 連線在本機回 `Could not resolve host: github.com`，GitHub API/tree/commits 頁面有 cache miss，因此**沒有可靠 commit SHA 可 pin**。表中 `main`／`master` 是查閱時分支，不可作永久版本；實際吸收前須取得 commit SHA、核對同一版 LICENSE 與測試。這是採用 gate，不影響本輪「參考哪些程式碼」的比較。

| 候選及原始檔 | 查到的可執行實作 | 授權／平台／依賴 | 與 EMEM 的適配決定 |
|---|---|---|---|
| **Secretive**：[repo](https://github.com/maxgoedjen/secretive)、[`SecureEnclaveStore.swift`](https://github.com/maxgoedjen/secretive/blob/main/Sources/Packages/Sources/SecureEnclaveSecretKit/SecureEnclaveStore.swift)、[LICENSE](https://github.com/maxgoedjen/secretive/blob/main/LICENSE) | `create(name:attributes:)` 對 `biometryCurrent` 使用 `[.biometryCurrentSet, .privateKeyUsage]`，以 `SecAccessControlCreateWithFlags` 和 `SecureEnclave.P256.Signing.PrivateKey(accessControl:)` 建不可匯出 P-256 key；儲存 opaque `dataRepresentation` 與 public key。`sign(data:with:for:target:context:)` 從 Keychain 載回 handle，呼叫 `key.signature(for: data).rawRepresentation`。這是**真實簽章程式碼**，最貼近 E。 | MIT，保留原 copyright/license；macOS、Swift/CryptoKit/Security/LocalAuthentication、Keychain、Secretive 的 `SecretKit` 等內部型別。repo README 說 Secure Enclave key 不能轉機／備份，Keychain 與 app bundle ID 綁定。 | **優先參考／可限量移植函式級模式；不整包引入**。需 A 自己定義 canonical action bytes、nonce/expiry、Candidate/owner/tenant 綁定、key enrollment、receipt schema 與 verifier。Secretive 的 `PersistentAuthenticationHandler` 允許沿用 authentication context；EMEM 若要求逐 action 人類互動，**不得照搬持續 context**。其 `LAContext.localizedReason` 以 app/key 名稱組字，未證明顯示 EMEM 精確 Candidate/action。 |
| **keypo-signer**：[repo](https://github.com/keypo-us/keypo-cli)、[signer 子專案](https://github.com/keypo-us/keypo-cli/tree/main/keypo-signer)、[子專案 LICENSE](https://github.com/keypo-us/keypo-cli/blob/main/keypo-signer/LICENSE) | 專案 README 公開 `create --policy biometric`、`sign --digest 0x<32-byte>`、`verify` 命令；`keypo-signer/Sources/KeypoCore` 存在。這表示任意 digest 簽章的 CLI seam 已被做過，但**本輪未成功讀到 sign/verify 實際原始函式**，不得把 README 當程式碼已驗證。另有 `keypo-approvald` Unix socket 及 checkout demo，需另審 caller/daemon 邊界。 | README 稱 MIT；子專案 LICENSE 頁連線未成功，條款以 repo 宣稱為準，未核原文。Apple Silicon、macOS 14+、Swift；wallet/Rust/iCloud/vault 是額外系統。 | **候選接口參考，不建議直接依賴或移植**。why_not_less：它具備我們需要的 digest-sign CLI 形狀。why_not_more：其預設 `open` policy 無認證，readme 也有可重用的 vault session；這些若照搬會打破 per-action authority。do_not_absorb：vault、wallet、approval daemon、session、iCloud 與新 CLI runtime。 |
| **EllipticCurveKeyPair**：[repo](https://github.com/agens-no/EllipticCurveKeyPair)、[`Sources/EllipticCurveKeyPair.swift`](https://github.com/agens-no/EllipticCurveKeyPair/blob/master/Sources/EllipticCurveKeyPair.swift) | `Manager.sign(_ digest:hash:context:)` 實際呼叫 `Helper.sign`；`AccessControl.underlying()` 用 `SecAccessControlCreateWithFlags`；提供 key generation、取公鑰及簽章範例。原始檔含 MIT 頭部。 | MIT（原始檔頭部，LICENSE 頁本輪未成功取回）；Swift 3/4 時代 API，Xcode/iOS/macOS 範例與舊框架相依。 | **只取 API 用法參考，不能直接採用 Manager**。程式註解明示 Secure Enclave 不可用時 fallback 到 Keychain private key，還會在找不到 key 時自動重建。EMEM E 方案若要求 non-exportable hardware key，這兩種 silent fallback 都必須 fail closed。why_not_less：它有完整 sign/verify call path。why_not_more：舊 API + fallback 將擴大審查面。do_not_absorb：自動 key 重建、Keychain 私鑰降級、整包 manager。 |

**具體節省**：Secretive 的 key access-control flags、opaque key handle 儲存/載回、公鑰匯出、簽章呼叫順序可以作 A6 macOS adapter 的直接實作參考；不需要從零摸索 CryptoKit/Security 互操作。A3 的 Ruby receipt 解析、欄位綁定、單次消費與 A4 materializer 仍是本產品自己的 contract/domain code。沒有候選含 EMEM 的 Candidate/Record schema 或既有 SQLite transaction，因此沒有「整包拿來就能用」的專案。

### 5.2 查過而不吸收的 Git repo

| 來源 | 淘汰原因及證據 |
|---|---|
| [sod](https://github.com/botanica-consulting/sod)（[MIT LICENSE](https://github.com/botanica-consulting/sod/blob/main/LICENSE)） | 有 Secure Enclave + Touch ID 每簽章的完整 CLI/SSH agent，README 寫明 macOS 13+、Swift 6、SSH agent protocol。這會給 EMEM 新增第二個常駐 agent/socket 和 SSH key/簽章語意；repo 也說 passcode fallback 與 fingerprint re-enrollment 不會失效。`Sources` tree 網頁 cache miss，無法本輪核其函式級程式碼。保留為 user-presence/agent 風險參考，**不採整包**。 |
| [age-plugin-se](https://github.com/remko/age-plugin-se)（[`Crypto.swift`](https://github.com/remko/age-plugin-se/blob/main/Sources/Crypto.swift)；[MIT LICENSE.txt](https://github.com/remko/age-plugin-se/blob/main/LICENSE.txt)） | `Crypto.swift` 使用 `SecureEnclave.P256.KeyAgreement.PrivateKey` 做 ECDH/解密；README：macOS 14+ 可生成/解密，Linux/Windows 只可加密。它不是 per-action message signing，吸收會引入 age/plugin/KEM 流程與第二套資料加密。只可參考 access-control policy 取捨。 |
| [webauthn-ruby](https://github.com/cedarcode/webauthn-ruby)（MIT） | Ruby server library 有 challenge/signature/sign_count 驗證範式；但需要 WebAuthn RP、browser origin、credential registration/state，與目前本機 CLI+stdio MCP 形狀不同。若未來選 WebAuthn passkey 方案再評估；本輪不引入 HTTP/browser/RP 第二套 authority。 |
| [GoDaddy hardware-enclave](https://github.com/godaddy/hardware-enclave)（MIT） | 真實跨平台 hardware-backed signing，macOS Swift bridge + Rust crate，另外 Windows TPM、Linux TPM/keyring、WSL bridge；repo 要 Rust 1.75+、macOS build 要 Xcode。對目前 Ruby/SQLite 的單機小 adapter 是過量 runtime，且 Linux keyring 並非與 Mac Secure Enclave 相同的安全保證。取威脅模型作參考，不導入整套 crate。 |

### 5.3 對 A/B 工作項的外部採用裁決

- **A5 Verification**：這是「驗證 Candidate/evidence」的產品規則，不是 biometric signing。Secretive 可提供 A6 的人類簽章原語，**不能替代 A5 evaluator 或自動產生合法 VerificationReceipt**。A5 仍需新寫 issuer，沿用本 repo evaluator／SQLite。
- **A6 Human Authority**：優先研究 Secretive `SecureEnclaveStore.swift` 的窄切片，目標是本機 macOS provider 使用 non-exportable P-256 key 對固定 canonical bytes 簽章；選 `biometryCurrentSet` 或 `userPresence` 是政策決策，不能默默採 sample 預設。若同 UID 程序能改簽章器顯示內容或簽任意 digest，Touch ID 仍可能被誤誘導；要有可核的 action/Candidate 顯示及簽署 bytes 一致性。無 Touch ID 裝置的處理也須明定 fail closed 或另一個同強度途徑。
- **A3 receipt 綁定／防重放**：外部 crypto library 只回答簽章數學有效；本 repo `memory_rows.idempotency_key UNIQUE`、`closeouts_one_terminal`、`BEGIN IMMEDIATE` 已有 transactional/unique 基礎。A 應在既有 SQLite 交易中做 nonce/receipt 單次消費與 Candidate+owner+tenant+action 等值核對，避免另建 ledger。WebAuthn sign_count 是參考概念，不能直接充當本地 receipt replay guard。
- **A4 materializer**：外部候選皆無 EMEM schema；唯一入口與 Candidate→Record 的轉換要在現有 Runtime/Store 完成。
- **B1/B2/B4**：查到的外部安全/記憶框架會新增第二套 ACL、capture 或比較器。B1 直接延伸本 repo `Runtime#read_rows`；B2 調 `Inbox.import`；B4 調 `HistoricalComparisonDerivation`。因此**外部 Git 沒有比本 repo 更可直接用的 B 線模組**。

**本輪外部搜尋限制**：先深入 macOS Secure Enclave signing，再補查記憶升格、簽署授權、防重放與語意更新來源（見 5.4）。不能把搜尋未命中寫成「全開源沒有」；採用前仍需 Git commit pin、實機 Touch ID 反證、License 同版核對及 caller→signed bytes 的端到端 trace。

### 5.4 補查跨缺口的 Git repo：能拿什麼、不能拿什麼

下列是對原研究「只深查一個 Git」的補正。**來源等級分開記**：S=取得實際原始碼或機器可讀 schema；D=取得設計／使用文件；R=只有 README。D/R 不能證明其執行期實作和測試真的滿足 EMEM 驗收。GitHub tree 和 `git ls-remote` 此輪有 cache miss／DNS 失敗，故不冒稱已 pin commit 或跑過測試。

| 缺口／repo | 可重用的精確部分與來源等級 | 相容性／限制／裁決 |
|---|---|---|
| **A3 receipt 綁定、防重放**；[PermitRail](https://github.com/chokonaira/permitrail)，[proof/receipt JSON schema](https://github.com/chokonaira/permitrail/blob/main/spec/permitrail.schema.json)，[Apache-2.0](https://github.com/chokonaira/permitrail/blob/main/LICENSE) | **S（schema），R（執行期主張）**。`proofPayload` 必填 `subject`、`audience`、`purpose`、`provider`、`nonce`、發行／到期時間；可選 `action`、`actionInputHash`、`evidenceHash`；`signedEnvelope` 指定 canonical JSON 的 Ed25519 簽章；action receipt 可帶 `proofId`／`inputHash`。這是 A3/A6 receipt 欄位與驗證反例的具體參照。README 主張單次使用和 replay guard，但執行期 source/test 此輪未讀到，不能當已驗證。 | TS/WebCrypto/Ed25519；EMEM 是 Ruby Runtime + macOS P-256 E 方案，整套 MCP gateway、provider、audit sink、Redis replay guard 會新增權威與 runtime。**採 schema/反例作設計參考，不引入 package**。A3 仍要在既有 Runtime/SQLite 做簽章／candidate-owner-tenant-action 綁定、到期與單次消費。`why_not_less`：只檢查 receipt 非空會被偽造；`why_not_more`：不需要第二個 gateway。 |
| **A4 Candidate→Record materializer**；[Agent Memory System](https://github.com/rrrrrredy/agent-memory-system)，[產品契約](https://github.com/rrrrrredy/agent-memory-system/blob/main/docs/product-contract.md)、[promotion 介面與狀態](https://github.com/rrrrrredy/agent-memory-system/blob/main/docs/promotion.md)，MIT（[repo 顯示](https://github.com/rrrrrredy/agent-memory-system)） | **D/R，未核實函式級 source**。promotion request 綁 candidate generation/content hash、目前 validation record、reviewed text hash、scope 與 expected parent；current validation 失效後 active memory fail closed。可把這些欄位映射為 A4 materializer 的前置條件與 stale/replay 驗收例。專案自己明說 reviewer/approver 是 caller-supplied attestation，**不驗證人類身分**，所以不能替代 A6。 | Go 1.25+、獨立 append-only ledger、private Git 與 retrieval pipeline；整包吸收違反本地單一 Runtime/SQLite/authority。**只參考升格時的精確綁定與失效規則**；A4 仍要在本產品唯一寫入入口實作。`why_not_less`：單純複製 Candidate 欄位不能擋 stale/跨主體；`why_not_more`：不建第二個記憶系統。 |
| **A6 同 UID caller 威脅參照**；[AIagentpass](https://github.com/Torutesu/AIagentpass) | **R，未核實 native source/license**。README 描述 non-exportable P-256、人類存在核准 key、signed XPC client、root-owned service、nonce/replay/scope。相較 Secretive，特點是把簽署端與 agent caller 分開，足以提醒 E 方案不能只把可任意簽 digest 的 CLI 暴露給同 UID agent。 | 其主用途是 Git commit/session/control plane，含 root daemon、Cloud、PostgreSQL、KMS 等。授權與 native 實作尚未核實，**不建議直接搬用**；若 A6 要防同 UID 程序，應先由 Mainline 定義威脅邊界，再決定是否需要更強 OS 隔離。 |
| **B4 語意更新的反面對照**；[Mem0 `memory/main.py`](https://github.com/mem0ai/mem0/blob/main/mem0/memory/main.py) | **S**。`add(..., infer=True)` 文件／原始碼說明會以 LLM 抽取事實並決定 ADD/UPDATE/DELETE；`update` 直接改 memory，另有向量與 embedding 管線。這可以參考 B4「比較結果需有可追的語意判斷來源」，但 LLM 推論本身不等於受信的 material effect／contradiction 證據。 | 引入另一個記憶儲存、embedding 與 LLM 更新決策；與既有 `HistoricalComparisonDerivation` 分類器重複。**不吸收**；B4 應從既有 records/evidence 形成可信 run，標註判斷來源，再呼叫本地分類器。 |

**跨 repo 結論**：查多個 Git 後，最值得拿的是三種**窄切片**：Secretive 的 macOS key/sign 呼叫實作、PermitRail 的 exact-action proof schema、Agent Memory System 的 promotion 綁定規則。它們分別處理「可簽」、「簽什麼與重放欄位」及「何時可升格」；沒有單一 repo 同時滿足 EMEM 的 A3/A4/A5/A6 與 B1/B2/B4。現有 B 管線仍比移入外部框架更直接。這是截至本輪**靜態、部分 source 可得**的裁決，不是外部模組實測通過。

### 5.5 成熟度與函式級再評估（回應 stars 質疑）

GitHub stars 是關注度，不是簽章安全或產品相容性證據。2026-10-01 查閱頁面顯示：Secretive 約 8.9k、Mem0 約 66.4k、WebAuthn Ruby 774、EllipticCurveKeyPair 722、age-plugin-se 255、keypo-cli 182；sod 14、hardware-enclave 9、PermitRail 4、AIagentpass 4、Agent Memory System 1。約數和即時星數會變動。這個分布要求將「可閱讀設計」與「可依賴第三方程式」明確分開。

| 候選 | 已核實的強證據 | 對 EMEM 的實際裁決 |
|---|---|---|
| [Secretive v4.0.0 原始碼](https://github.com/maxgoedjen/secretive/blob/v4.0.0/Sources/Packages/Sources/SecureEnclaveSecretKit/SecureEnclaveStore.swift)、[release](https://github.com/maxgoedjen/secretive/releases) | Repo 有約 8.9k stars、456 commits；release 頁有 v4.0.0 與 build/attestation，且已讀 **v4.0.0 tag** 的 `SecureEnclaveStore.swift`。`SecureEnclave.Store.create` 依 `.presenceRequired` / `.biometryCurrent` 選 `.userPresence` / `.biometryCurrentSet` 加 `.privateKeyUsage`，產生 P-256 key 並存 opaque handle；`sign(data:with:for:target:context:)` 從 Keychain 載回 key，對傳入 `data` 簽章。**重要：在這個 sign 函式中，`provenance`、`target` 沒有參與檢查或 signed bytes 形成。** | **可作 A6 平台 adapter 程式碼參考；不能直接充當 EMEM 人類同意 provider。** EMEM 必須自行確保 UI 顯示與 canonical signed bytes 一致、action/candidate/owner/tenant 綁定、nonce、防重放及單次核准。tag 已可重讀，但同 tag 授權檔、完整 commit SHA、呼叫端／測試與實機反證仍待核；release 本身不驗證 EMEM 的 consent。 |
| [Apple Secure Enclave P-256](https://developer.apple.com/documentation/cryptokit/secureenclave/p256)、[access control flags](https://developer.apple.com/documentation/security/secaccesscontrolcreateflags)、[LAContext reuse](https://developer.apple.com/documentation/localauthentication/lacontext/touchIDAuthenticationAllowableReuseDuration) | 官方 API 確認 P-256 簽章、`.biometryCurrentSet`／`.userPresence` 與 `.privateKeyUsage`；Apple 說 `touchIDAuthenticationAllowableReuseDuration` 預設 0，但可設非零而重用認證。 | **A6 的平台規格基準**。要逐次人類動作，須核實 provider 的 context、fallback 與簽署時顯示，不可只看到 Touch ID 成功就宣稱人同意某筆記憶。 |
| [Microsoft MPSS](https://github.com/microsoft/mpss) | MIT、287 commits、repo 有 `tests/`；README 明寫 macOS 可用 Secure Enclave，**不可用時退到 Keychain**，也提供跨平台 C++/OpenSSL provider。GitHub 頁面僅 7 stars。 | **退選 A6 依賴**：fallback、跨平台 C++／OpenSSL 成本與本地 macOS+Ruby 邊界不合；可參考測試案例，不以企業帳號或 commit 數取代適用性核對。 |
| [PermitRail schema](https://github.com/chokonaira/permitrail/blob/main/spec/permitrail.schema.json)／[repo](https://github.com/chokonaira/permitrail) | Apache-2.0，4 stars、0 forks；實際讀到的是 proof/receipt JSON schema。README 有 replay 與簽名執行路徑主張，函式與測試未核實。 | **只參考 A3 欄位和反例，不引入程式碼**。待函式級 source/test 可讀且可 pin 後才能重新討論採用；即使通過，仍是 TS/Ed25519 與本地 Ruby/P-256 不一致。 |
| [Agent Memory System](https://github.com/rrrrrredy/agent-memory-system) | MIT、1 star、16 commits；promotion 文件有精確綁定，專案明說 caller-supplied approver 不驗人類。已讀 `go.mod` 確認 Go 1.25 與 MCP/age 等依賴；promotion 函式與測試未核實。 | **只參考 A4 升格不變量，不依賴程式碼**。其新 ledger/private Git/MCP 路徑不吸收；A6 人類身分缺口原專案也未解。 |
| [Mem0 原始碼](https://github.com/mem0ai/mem0/blob/main/mem0/memory/main.py)／[repo](https://github.com/mem0ai/mem0) | Apache-2.0、約 66.4k stars，`infer=True` 的 add/update 流程可見。 | **成熟但 B4 不採用**：它會引入另個記憶儲存與 LLM 更新機制；本地已有 `HistoricalComparisonDerivation`，缺的是可信輸入而非另一個分類框架。 |

**採用門檻與省工範圍**：目前沒有外部 repo 達到「整包可直接依賴」；Secretive 達到「v4.0.0 函式級可移植參考」，Apple 官方文件是平台規格；PermitRail／Agent Memory System 降為「契約參考」，Mem0／MPSS 退選。能省的是重新探索 Secure Enclave key 存取與 receipt 欄位的時間；不能省 A3/A4/A5/A6 的 EMEM domain binding、唯一寫入與端到端反例。除 Secretive source 已鎖 v4.0.0 tag 外，外部 Git commit、同版授權、source/test、實機行為尚未完成核對，任何整包採用仍屬 **NO-GO**，不據此改 A/B checkpoint。

## 6. A／B 可直接採用的執行結論

### A 線

- **優先入口**：沿用既有 `Runtime.write_row`／SQLite 與 resource evaluator；接續 A worktree 的 A1/A2 止血與具名假 receipt 反例。
- **必要改動**：A5 issuance、A3 strict resolver+綁定/防重放、A4 唯一 materializer；Runtime 在既有授權先行的 `read_rows` seam 增加受控內容 projection。A6 依 E 決策建立 provider；未決前保持拒絕。
- **blocking decision**：Human Authority 防模型自填，還是連同 UID 程序也防？E 方案的 OS/Host 信任通道與 receipt 綁定如何成立？不得從 LocalAuthentication 成功直接推論已解決。
- **驗收反例**：任一 surface generic Record write、任意非空假 receipt、跨 candidate/owner/tenant receipt、receipt 重放、沒有合法 Candidate、授權失敗後仍有資料讀取或副作用，都必須被拒且留下對應證據。

### B 線

- **優先入口**：B1 沿用既有 `read_rows` 授權呼叫及先授權後存取順序，消費 A 增加的內容 projection；B2 只呼叫 `Inbox.import`；B4 只呼叫 `HistoricalComparisonDerivation`；B3 僅取契約清單；B5 延用既有 queue/ledger。
- **必要改動**：MCP capture/read wrapper、capture 前完整授權、closeout 的可信 historical run 形成與分類器接線。B3/B5 在 `9aef252` 的 checkpoint 已 APPROVE，不重開。
- **blocking dependency**：B1 依賴 A 的內容 seam 與 checkpoint-2；B2 需要 A/B 協作在 snapshot 前驗 trusted binding，且 Host metadata 不可由 caller arguments 自填；契約變更由 A 線單一 writer 管理。
- **驗收反例**：未授權 read 不得先取資料；capture 不可繞過 Inbox；caller 填錯 comparison category 不可控制結果；due 摘要不得洩漏原始記憶內容。

## 7. 待驗證與交接事項

### 7.1 後續狀態快照（2026-10-01 17:26 Asia/Taipei）

在回答「是否都查清楚」時重新讀取工作樹：A 已進至 `33c4f48`（repair-03；repair-02 為 `ea09f5c`），且 `contract.rb`、`runtime.rb`、`conformance_3a.rb` 有**正在施工的未提交修改**。A repair-02 handoff 自述 3a 33/33、3b 46/46、3c 485/485，並仍列 A3 前 Record 可偽造、checkpoint-1 未到；這是該 handoff 的回歸紀錄，不是本研究重跑或最新 A 驗收。A repair-03 的 manifest 缺失 fail closed 已提交，但未提交修改未納入本研究裁決。

B 仍在 `9aef252`，但 `inbox.rb`、`conformance_3b.rb` 有未提交修改，另有 `.work/handoff/EMEM-B2-CAPTURE-SEAM-20261001.md`。該 handoff 明列 B2 **IN_PROGRESS／等 A capture 前授權接縫**，無真 MCP capture tool、沒有 B2 acceptance；指出 Tempfile 隨機路徑的重試 provenance 衝突與 `.txt` PLAIN_TEXT_V1 不准入，並記錄以測試替身取得的 3b 51/51。這些比本研究 §3 初次 B2 靜態盤點更新，**不得把替身通過寫成端到端驗收**。B3/B5 的既有 checkpoint 不因 B2 施工而重開。

**狀態結論**：內部可重用來源已辨認；當前 A/B 實作和最終採用仍在移動，不能宣稱「都查清楚／可直接上線」。研究建議供 Mainline 與 A/B 參考，使用前以最新 worktree、diff 和驗收 receipt 重核。

### 7.2 再次重核（2026-10-01 17:43 Asia/Taipei）

A/B 在本研究期間繼續施工，上一節的 dirty 狀態已過時。這次唯讀 `git` 重核：A `22dab55`、B `ed5171b`，兩者 working tree 均乾淨；EMEM main 仍 `e85b0fb`。A 的 `ee7af01` 已提交 `Runtime#read_rows_with_content(surface:, owner:, binding:)`，`22dab55` 是其定點 review 交付包；[A-seam handoff](/Users/matt/Documents/ChatGPT/知識庫-emem-a/.work/handoff/EMEM-A-SEAM-REVIEW-20261001.md) 記載 3a 43/43 與六個變異轉紅，**並明說審過後 B1 才解鎖**。本研究未重跑、也未見其獨立互審 verdict，故目前只標「已提交、待互審」，不標 checkpoint-2 APPROVE。

B 的 `ed5171b` 是 B2 **部分 checkpoint**：`Inbox#import` 傳遞 capture binding，缺前置授權入口時 fail closed；[B2 handoff](/Users/matt/Documents/ChatGPT/知識庫-emem-b/.work/handoff/EMEM-B2-CAPTURE-SEAM-20261001.md) 記載互審為 `APPROVE AS PARTIAL CHECKPOINT`、3b 51/51。但 B2 仍 `IN_PROGRESS / BLOCKED_ON_A_SEAMS`：A 尚需提供 capture 前授權和文字／檔案共用的穩定 source seam，B 尚需真 MCP stdio capture、重試與拒絕路徑證據。替身正例不代表正式授權。B3/B5 既有 APPROVE 不重開。

## 8. 現在怎麼處理：以內部來源為主的最小交接

1. **停止廣泛外部搜尋。** 外部只保留 [Secretive v4.0.0](https://github.com/maxgoedjen/secretive/blob/v4.0.0/Sources/Packages/Sources/SecureEnclaveSecretKit/SecureEnclaveStore.swift) 作 A6 平台簽章 API 參考；PermitRail、Agent Memory System、Mem0 都不作本輪依賴候選。沒有新的內部 measured gap，不再以 stars 或其他 Git 增加範圍。
2. **A 先收斂已有工作。** A1/A2 以最新已提交 repair 及其 checkpoint receipt 為準；A-seam `ee7af01` 待獨立互審 verdict，通過後才通知 B 解鎖 B1。接著由 A 在既有 Runtime/SQLite 提供 B2 capture 前授權與共用 source seam；不讓 B 在 MCP 重寫 ACL。A5/A6 先產生合法 receipt，再做 A3 驗證、A4 唯一 materializer；A6 E 方案未定案仍 fail closed。
3. **B 消費 seam，不重造管線。** B2 已提交 binding 傳遞的部分 checkpoint；待 A 的兩項 seam 後，B 用既有 `Inbox.import`/`EvidenceSnapshot` 做真 MCP stdio 端到端驗收。B1 只消費 A 的 `read_rows_with_content`，不自行過濾；B4 只接現有 `HistoricalComparisonDerivation` 並形成可信 run。B3/B5 不重做。
4. **ai-core 的取用界線。** `<ai-core>/skills/global-memory-system/scripts/canonical_import_gate.py` 的同源快照、鎖定寫入、回退和 `<ai-core>/scripts/control_plane_authority_store.py` 的 hash/lineage/replay 反例，作 A3/A4 的實作與驗收藍本；因 Python JSONL/visible-thread scope 與 EMEM Ruby/SQLite 不同，**不直接跨產品呼叫、不新增第二資料庫**。`approval_id`／`reviewer` 可被 caller 自填或計算，絕不當 A6 真人證明。
5. **交付判準。** 研究票只回答「哪些現成、接線或新寫」，本報提供 source/符號/測試位置和限制；A/B 的 GO 僅由最新提交、互審 verdict 與真 runtime/conformance receipt 判定。主線整合在 checkpoint-3 之前不得因研究報告而提前宣稱完成。

1. Main 對 A/B 的 branch 是否已整合：以 Mainline 決策為準；本研究不 merge、不 cherry-pick。
2. B `9aef252` 的 B3/B5 已有 Owner 互審 APPROVE checkpoint；本研究不重開。合入 main 的時序與衝突仍由 Mainline 裁決。
3. A `70c155a` 的 A1/A2 repair re-review 明示 `write_row_via` 仍可偽造與 checkpoint-1 未到；本研究不把它標成完整權威封鎖。
4. `devflow_context_map.tsv` 缺失原因／實際配置位置待 repo owner 補正；CodeGraph 已成功查詢，不因 map 缺失停止本次靜態研究。
5. 本報未執行測試、validator、CLI/MCP 或 Apple API；所有產品行為結論是靜態 source/history evidence，不能宣稱 runtime 驗證。

---

## 研究 receipt

- **scope**：只讀 EMEM repo/history/worktree、ai-core source/tests 與官方文件；只新增本研究 handoff，無產品程式、契約、依賴或外部服務變更。
- **local evidence**：EMEM main `e85b0fb`；A `1307615`；B `9aef252`；ai-core `c4b97b6`。來源路徑與符號列於上文。
- **external evidence**：Apple Developer Documentation；Secretive、keypo-signer、EllipticCurveKeyPair、sod、age-plugin-se、webauthn-ruby、GoDaddy hardware-enclave、PermitRail、Agent Memory System、AIagentpass、Mem0 的 GitHub source/schema/docs/repo，查閱日期 2026-10-01；各來源證據等級、授權與取得失敗限制置於第 5 節。
- **驗證**：以 CodeGraph source/callers、Git status/HEAD/history、`sed`/`rg` 靜態檢視交叉核對；未執行程式或測試。
- **rollback**：新增本 handoff 檔可單獨刪除；未改其他檔案。
