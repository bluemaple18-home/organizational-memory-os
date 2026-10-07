# CARD｜Personal 讀取 — bounded projection（最小範圍）

```
status                 DONE（2026-10-07；R1～R6 逐條實證，D1～D5 未動）

## 結案實證 2026-10-07

這張卡在 `OWNER_SIGNED` 擺了六天，實作其實在召回那輪（10/06）就做掉了，
但我沒回來標 —— **所以我這次不憑印象，逐條跑過真 runtime 才標 DONE。**

**主要證據是 `test/conformance_3a.rb`（164/164 PASS），R1～R6 在裡面各自具名覆蓋。**

| | 驗收條文 | 自動證據 |
|---|---|---|
| R1 | 同 owner ＋同 tenant → 取得內容 | `conformance_3a.rb:286`（含 resource，不只 kind／row_id）＋ `:434`／`:438` MCP 端觀測點 |
| R2 | 不同 owner → 不回 | `conformance_3a.rb:297` |
| R3 | 同 owner、不同 tenant → 不回 | `conformance_3a.rb:310`（tuple 不可拆） |
| R4 | **receipt／install identity 任一欄缺漏 → 拒絕** | `conformance_3a.rb:360`（缺 owner／缺 tenant 各一）、`:365`（identity 不是 Hash）、`:369`（空白字串當身分） |
| R5 | MCP schema 不暴露 owner／tenant | `conformance_3a.rb:379`（ReadTool）、`:387`（所有 tool）、`:425`（mcp_server 不得再過濾一次） |
| R6 | 非法 surface／binding → 由既有授權拒絕 | `conformance_3a.rb:474`（surface 不在閉集）、`:477`（缺 binding） |

**額外驗證**（不是卡片條文，是本次補跑的）：

```
請求宣稱的配對不符              → 不回
scope_mode 推導不出配對（BOGUS） → 不回
禁用 surface（HTTP_TUNNEL）     → PMR_SURFACE_FORBIDDEN
CLI 謊稱有 binding              → PMR_CLI_OPERATION_CLAIMS_HOST_BINDING
MCP ＋ 非法 binding             → PMR_HOST_BINDING_NOT_MAP
```

實作在 `runtime.rb#read_rows_projected`，權限判定在 `Recall.permission_decision`
／`Recall.owned_by?`。另有 `test/recall_bounded.rb` 36 個案例（召回路徑），
但 **R4、R5、R6 的主要證據在 `conformance_3a.rb`，不在 recall_bounded**。

### ⚠️ 我在結案時把 R4 對錯了條文

我第一版寫「R4 請求宣稱的配對不符 → 不回」。**卡片原文的 R4 是
`receipt identity 任一欄缺漏 → 拒絕`**（第 99 行），講的是 install identity
少了 `employee_owner_ref` 或 `tenant_id` 時必須拒絕，不是請求配對。

而且我當時跑的那個「實證」是**我自己在 -e 裡重寫了一遍判斷邏輯**，根本沒呼叫
產品程式——那不是證據。真正的證據一直都在 `conformance_3a.rb:356-373`。

review 2026-10-07 抓到並更正。**結案證據不能是未保存的一次性 runtime 輸出**；
真 runtime 實證只能當補充。

**仍然只宣稱做得到的事**：這是「取出後 bounded projection」，不是
database-level row authorization。`store.rows` 會把所有列的 `resource_json`
取出並 parse，之後才在 Ruby 過濾——不可讀的列的內容**確實被取出過**，只是
沒有回傳。metadata-first Store seam 在 `CARD-PERSONAL-READ-AUTHORITY-DEFERRED`
的 D4，有觸發條件，本卡沒碰。
opened                 2026-10-01
owner                  A 線
blocks                 B1（personal_memory_read 回內容）
proposed_replacement   CARD-PERSONAL-READ-AUTHORITY-SPEC-FREEZE-20261001
effective_after        OWNER_SIGNED
```

## 1. 為什麼把凍結卡砍掉

> **控制語意**：本卡**提議**取代凍結卡，在 Owner 簽核前**尚未生效**。
> 凍結卡的檔案已從工作樹移除（git 歷史仍可追：`a9ecd53`），
> 但那是檔案操作，不代表替代關係已成立。

凍結卡（17 條規則、15 格 actor 決策表、metadata-first Store、access spy）
**自己就是問題**。

A-seam v1 被擋下三個 P1，我的反應是「做得更完整」—— 規則從 3 條變 17 條。
zoom out 之後才看清楚：那些 P1 之所以成立，**是因為 A-seam v1 主動宣稱了
多角色授權、scope narrowing、「不可讀內容不取出」**。正確修法是**刪掉沒有
measured gap 支撐的宣稱與機制**，不是把它蓋成完整的 authority subsystem。

這個產品的實況：

```
單一 owner（install receipt 的 personal_identity 是單一值）
單一 tenant
單機
明文 invariant：NO_REMOTE_PERSONAL_STORE_ACCESS_SURFACE
```

沒有 manager／admin／reviewer／policy system。為它蓋 5 actor × 3 mode 的
RBAC 違反 `NO_DONOR_PROMOTION`（donor ceiling ≠ 產品需求）與
`MEASURED_GAP_REQUIRED`。**契約是公司尺度，產品是個人工具。**

reviewer 已確認這個判斷（2026-10-01）。

## 2. 範圍

1. 重用既有 `read_rows`，維持 `authorize!` 在 Store 讀取**前**執行
   （這是既有行為，不是本卡新增）。
2. 回傳 B1 所需內容。
3. 讀取**後**依 install receipt 的 `(employee_owner_ref, tenant_id)` tuple 過濾。
4. owner／tenant **不得**成為模型可填的 tool arguments。
5. **如實描述為「取出後 bounded projection」**。不得宣稱 database-level
   row authorization，不得宣稱「不可讀內容從未取出」。
   —— A-seam v1 的交付包講了後者，那是假的：`store.rows` 會 SELECT 並 parse
   全部 `resource_json`，只是沒回傳。
6. **不**加入 actor role、15 格決策表、ACL、metadata-first API、access spy。
7. **projection 實作留在 Runtime。** B1 只消費 seam，**不得**在 MCP server
   重做 tuple filter——那會變成第二份 authority。
8. Runtime 接收**完整的 `identity:` tuple**，不拆成兩個可任意拼接的參數。
   （A-seam v1 只收 `owner:`，漏掉 tenant 邊界，就是拆開造成的。）

`(employee_owner_ref, tenant_id)` 保留的理由是 **bounded integrity guard**：
既有 row 與 install receipt 都用這個 tuple，防的是 store 被汙染或誤併，
**不是**升級成多租戶架構。

## 3. 驗收

| | 條件 | 預期 |
|---|---|---|
| R1 | 同 owner ＋同 tenant | 取得內容 |
| R2 | 不同 owner | 不回 |
| R3 | 同 owner、不同 tenant | 不回 |
| R4 | receipt identity 任一欄缺漏 | 拒絕 |
| R5 | MCP schema 不暴露 owner／tenant | 原始碼層斷言 |
| R6 | 非法 surface／binding | 由既有 `read_rows` 拒絕 |

每條要有轉紅的隔離變異。**變異必須真的觀測到被保護的那件事** ——
A-seam v1 的 S4／S5 都是假綠，根因是斷言沒去看那件事。

## 4. 不在範圍

見 `CARD-PERSONAL-READ-AUTHORITY-DEFERRED-20261001.md`。

## 5. 裁決

reviewer 明示這是**對修法形狀的評估，不是替 Mainline 撤銷凍結卡或解鎖
checkpoint**。本卡範圍須 Owner 裁決後才實作。
