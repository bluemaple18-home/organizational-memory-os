# Review 交付包｜governance 配對改由 scope_mode 推導（兩套詞彙對齊）

```
base       fcefd5c
review     b5927f6      ← 單一 commit
card       .work/handoff/CARD-VISIBILITY-FIELD-SEMANTICS-CLEANUP-20261001.md
reviewer   唯讀、對固定 commit；只有 P0／P1 阻擋
```

## 0. 這張卡原本在等 Owner 選，但不該等

卡上列了三個選項（以哪一套詞彙為準、要不要改欄位名、要不要回溯）。
查清楚之後**兩個問題都不需要 Owner**：

```
① 「選哪一套詞彙」—— 契約裡已經有答案
   minimal_evidence_package_shape.rb 早就在比對
     package["ownership_mode"]   == mode_definitions[scope_mode]["ownership_mode"]
     package["visibility_scope"] == mode_definitions[scope_mode]["visibility_scope"]
   **一個 validator 已經假設了推導，而寫入端沒做。**
   所以這不是選擇題，是把漏做的推導補上。

② 「既有列要不要回溯」—— 這個問題本身是錯的
   store 是 append-only、in_place_record_overwrite 是 correction_flow 明列的
   forbidden、而且 store 真的有 trigger 擋 UPDATE。**回溯不是一個選項。**
```

真正要解的是 §3。

## 1. 修前的狀況

```
產品寫入   ownership_mode   = EMPLOYEE_OWNED
           visibility_scope = EMPLOYEE_PRIVATE

契約宣告   ownership_modes   = EMPLOYEE_CONTROLLED / COMPANY_MANAGED_EMPLOYEE_CONTEXT
                              / JOINT_WORK_CONTEXT
           visibility_scopes = SELF_ONLY / EMPLOYEE_AND_POLICY_SYSTEM
                              / WORK_CONTEXT_PARTICIPANTS
           mode_definitions  = EMPLOYEE_PRIVATE / COMPANY_MANAGED_PERSONAL
                              / SHARED_WORK_CONTEXT
```

`EMPLOYEE_OWNED` **不在任何宣告的詞彙裡**；`EMPLOYEE_PRIVATE` 是
`mode_definitions` 的**鍵**，不是 visibility scope ——
**以配對其中一半命名的欄位，裝的是配對本身的名字。**
而且沒有任何 validator 檢查過這兩個欄位的值。

## 2. 修法

`governance.ownership_mode` 與 `visibility_scope` 由
`applicability.scope_mode` 經 `mode_definitions` 推導 —— candidate 本來就有
那個欄位，所以配對有來源。

```
修後   scope_mode       = EMPLOYEE_PRIVATE
       ownership_mode   = EMPLOYEE_CONTROLLED
       visibility_scope = SELF_ONLY
```

| | |
|---|---|
| 契約 | `ownership_visibility_contract.row_governance_derivation`（rule／why／legacy_rows_rule／forbidden 三項） |
| 產品 | `Contract.governance_pair_for`；inbox 改推導；recall 的兩個寫死常數改成推導方法；`owned_by?` 改比 `scope_mode`；CLI 與 MCP 的請求也改推導 |
| 閘門 | evaluator 對 Candidate 與 Record 都強制「配對必須與自己的 scope_mode 相符」 |
| fixture | 契約自己的兩份 negative fixtures 共 14 處舊值改成正規值；`support.rb` 一處 |

**evaluator 那條只對新寫入生效**：它只驗 `test_case`，不重驗既有列。

## 3. ⚠️ 最關鍵的一條：舊列不得消失

store append-only ＋ 禁止就地改寫 → 修前寫入的列**永遠**帶舊值，
包括 Owner 2026-10-04 真人測試存下的那一筆。

**若讀取端改成比配對，那筆記憶會突然召不回來。**

解法是比**從來沒漂移過的那一個欄位**：`scope_mode` 在舊列與新列都是
`EMPLOYEE_PRIVATE`。請求宣稱的配對仍然在 `request_problem` 以契約映射驗過，
所以三欄仍然承重，只是驗在對的地方。

**「讀取端同時接受兩套詞彙」不採用** —— 那是把漂移永久化。
契約的 `legacy_rows_rule` 把這個理由寫明。

測試：`test_a_legacy_row_is_still_recallable`。它把列改回修前的舊值
（拆 trigger 做 fixture 手術，**註解裡說明那不是產品路徑**），
再確認仍然召得回來。

## 4. fixture 為什麼也要改

改完 evaluator 之後 `validate_personal_memory_runtime_contract` 立刻紅了：

```
FAIL 負例 base 必須本身通過，否則每個負例都可能是因為別的原因被拒
FAIL pmr-neg-18 預期 PMR_CLI_OPERATION_CLAIMS_HOST_BINDING，
     實際 PMR_ROW_RESOURCE_FAILS_RESOURCE_CONTRACT
（以下 20 條同形狀）
```

**契約自己的 fixture 用的是舊詞彙。** 那正是「兩套詞彙」的另一半證據。
改了 14 處（只改 `EMPLOYEE_OWNED` ＋ `EMPLOYEE_PRIVATE` 那一對，
不動其他已經正規的值）。

`personal-memory-negative-fixtures.json` 裡的 `EMPLOYEE_OWNED_FOREVER`
是刻意的負例，**不動**。

## 5. 測試與變異

`test/governance_derivation.rb` 6 條：

```
新列帶推導出的配對（並從 SQLite 直接確認）
四個產品檔都不得寫死 EMPLOYEE_OWNED 或把 mode 名字當 visibility_scope
配對與自己的 scope_mode 不符 → 寫入被拒
不認識的 scope_mode → 被拒
**舊列仍然召得回來**（§3）
讀取端比 scope_mode 且不得比列上的配對
```

三個變異各自轉紅：

```
inbox 退回寫死舊值           → 4 errors 1 failure
evaluator 不檢查配對         → 1 failure
讀取端退回比列上的配對       → 2 failures
  ← 其中一條正是「舊列仍召得回來」抓到的
```

## 6. 回歸

```
3a 164/164   3b 87/87   3c 508/508   upstream 5/5
三個 validator PASS   drift 9 files PASS
g6 32+6   verification_seam 10   promotion_to_record 15
promotion_repair_01 12   recall_bounded 36   mcp_tool_calls 16
correction 22   gate_parity 12   governance_derivation 6
```

> `surface_coverage` 未重跑（16 分鐘，本輪沒有新增對外表面）。

## 7. 我自己知道的弱點

1. **只支援一個 scope mode。** `Recall::SUPPORTED_SCOPE_MODE` 仍是單一值；
   另兩個 mode（`COMPANY_MANAGED_PERSONAL`／`SHARED_WORK_CONTEXT`）的推導
   會正確運作，但沒有任何路徑會產生它們，所以**那兩條映射沒有被實際走過**。
2. **`test_a_legacy_row_is_still_recallable` 用拆 trigger 製造舊列。** 真實的
   舊列不需要手術，但這條測試需要——所以它測的是「讀取端能不能處理那個形狀」，
   不是「真實遷移路徑」。
3. **MEP 那條路徑仍然沒有產品實作**：`minimal_evidence_package_shape` 比對的
   是證據包，而實際產出的 envelope 不帶這兩個欄位（升格卡就記過）。
   本輪讓寫入端與它的假設一致了，但那條路本身還沒接上。
4. `runtime.rb` 1200+ 行、evaluator 600+ 行。重構卡已開。

## 8. 請你回答

```
Q1  §0 的判斷（這不是選擇題）成立嗎？還是你認為仍該由 Owner 裁決？
Q2  §3 的「比 scope_mode 而非比配對」有沒有讓三欄實際變鬆？
Q3  §4 改契約自己的 fixture，有沒有動到某個負例原本要測的東西？
Q4  §7.1 的兩條未走過的映射，需要在本輪補 fixture 嗎？
```

---

# 附：交付包已重打（2026-10-07）

```
~/OMOS-Personal-Memory-41f87d1.zip
SHA-256  8dc988bda232dd0107c0e8fb2d69a2943ef9a483a7d371fd047e6e2c71900263
大小      10 MB／1933 檔
```

**從這個 ZIP 裝到全新沙箱，整條鏈空手走過一次**：

```
安裝               doctor: 25 OK / 5 WARN / 0 FAIL
1 存進去           candidate …7316f4e4
2 查核             PASS
3 你同意           已升格成記憶：urn:omos:…record:af85ab7b…
4 叫出來           已查核並經你同意的記憶（DECISION）
5 改掉記錯的       已生效：INVALIDATED／舊的紀錄仍然保留：…af85ab7b…
6 作廢後            沒有相關的記憶（不再召回）
7 governance       scope_mode=EMPLOYEE_PRIVATE
                   ownership_mode=EMPLOYEE_CONTROLLED
                   visibility_scope=SELF_ONLY   ← 正規值
8 舊紀錄仍在        Candidate 1／Record 1／SupersessionReceipt 1／
                   CorrectionProposal 1／VerificationReceipt 2／
                   AcceptanceReceipt 2／SupportLink 2
```

包裡不殘留舊詞彙（`lib/omos/*.rb` 的 `"EMPLOYEE_OWNED"` 計數 = 0）。

**正式環境零接觸**：`~/.omos` 的殘留空 DB mtime／size 未變（依 Owner 指示保留）、
`~/.claude/skills` 仍只有 `pptskill`／`synced`、launchd 的 omos job = 0。

## 家目錄現在有兩包

```
~/OMOS-Personal-Memory-41f87d1.zip   本輪，完整
~/OMOS-Personal-Memory-a8ba07d.zip   10/5，**缺升格／召回／更正／詞彙對齊**
```

舊那包只有「存入 ＋ 每週回顧 ＋ 關帳」。**要不要刪掉由 Owner 決定**
（上一次的同類情形是刪掉舊包，只留帶 commit 戳的新包）。
