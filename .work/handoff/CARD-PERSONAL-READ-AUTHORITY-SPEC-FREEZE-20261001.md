# CARD｜Personal 讀取授權 — 契約凍結

```
status      SPEC_FREEZE（未開始實作）
opened      2026-10-01
owner       A 線
blocks      B1（personal_memory_read 回內容）
replaces    A-seam 第一版（ee7af01，已於 <本卡 commit> 撤除）
```

## 1. 為什麼是凍結卡而不是 repair-04

A-seam 第一版被 review 擋下三個 P1。**修法形狀**判定如下：

| 輪次 | 症狀 | 修法形狀 |
|---|---|---|
| A1/A2 repair-03 | manifest 缺失 fail open | 補一個觀測點 |
| A-seam S5 | 只測 `SELF_ONLY`，`readers_for` 寫死也綠 | 補一個觀測點 |
| A-seam S4 | 沒觀測 store，`authorize!` 移到取資料後也綠 | 補一個觀測點 |

同一個根因第三次：**宣稱的保護，斷言沒有真的去看那件事。**
依 `same-root-cause-third-failure-hard-stop` 必須 Hard Stop，
停掉 repair 線、改開凍結卡。

加上 P1-1 的性質：我把
`visibility_scopes[*].default_readers`（**描述**「這個 scope 可以被哪些角色讀」）
當成「**caller 持有**這些角色」。那不是邊界沒補好，是**用錯了契約的表** ——
整個授權演算法要重做。

## 2. 要凍結什麼

### 2.1 決策來源：`actor_action_policy`（不是 `default_readers`）

契約本來就有完整決策表，**5 actor × 3 mode，每格帶 decision 與
required_conditions**。凍結的意思是：**15 格全部列出並各自處理**，
不是只處理現在踩到的那一格。

| actor | EMPLOYEE_PRIVATE | COMPANY_MANAGED_PERSONAL | SHARED_WORK_CONTEXT |
|---|---|---|---|
| EMPLOYEE | ALLOW `is_owner` | ALLOW `is_owner` | ALLOW `source_acl_allows_requester` |
| MANAGER | **DENY** | CONDITIONAL `manager_business_need` + `company_policy_allows_manager_read` + `employee_notice_given` | CONDITIONAL `source_acl_allows_requester` + `manager_business_need` |
| ADMIN | **DENY** | CONDITIONAL `break_glass_approved` + `audit_reason_recorded` + `employee_notice_given` | CONDITIONAL `admin_policy_scope_allows` + `audit_reason_recorded` |
| REVIEWER | CONDITIONAL `review_assignment` + `employee_consent` + `redaction_complete` | CONDITIONAL `review_assignment` + `company_policy_allows_review` | CONDITIONAL `review_assignment` + `source_acl_allows_requester` |
| SYSTEM | CONDITIONAL `policy_bound_system` + `is_owner_context` | CONDITIONAL `policy_bound_system` + `source_acl_propagated` | CONDITIONAL `policy_bound_system` + `source_acl_propagated` |

**凍結的規則：**

- **F1** `CONDITIONAL` 而條件未被證明 → **DENY**。不得視為 ALLOW。
- **F2** 條件要有**證據**，不是宣稱。`is_owner` 由 identity tuple 比對成立；
  其餘條件（`source_acl_allows_requester`、`review_assignment`、
  `policy_bound_system`…）在本產品**都還沒有證據來源**，因此**一律 DENY**。
- **F3** personal MCP 的 actor **只能是 `EMPLOYEE`**，不得主張其他 actor。
  要主張別的 actor 必須有 authority 來源，本產品目前沒有。
- **F4** 表上沒有的 (actor, mode) 組合 → DENY（未知不等於允許）。
- **F5** 落地後，EMPLOYEE × SHARED_WORK_CONTEXT 因 F2 也是 DENY。
  **這是刻意的**：`source_acl_allows_requester` 沒有來源，不能假設成立。

> 所以第一版能讀到的三種「自己的列」裡，只有
> `EMPLOYEE_PRIVATE` 與 `COMPANY_MANAGED_PERSONAL` 會留下來，
> 而且**都要 `is_owner` 真的成立**。

### 2.2 scope 收窄是**上限**，不是集合交集

```
source_acl_inheritance.rule:
  "source ACL is a ceiling; personal memory may narrow but cannot widen
   without promotion gate"
```

- **F6** binding 的 `effective_scope` 是**上限**：row 的 visibility 比上限寬 → DENY。
  收窄到 `SELF_ONLY` 的 session 不得讀到較寬 visibility 的列。
- **F7** 放寬一律走 `promotion_widening_gate`，讀取路徑**不得**放寬。

### 2.3 identity 是不可拆的 tuple

- **F8** `(employee_owner_ref, tenant_id)` 必須**同時**比對。
  同 owner、不同 tenant → DENY。
- **F9** tuple 來自 install receipt 的 `personal_identity`，由 MCP server 讀本機檔案。
  **MCP tool schema 不得把這些欄位暴露成模型可填的參數。**
- **F10** tuple 任一欄缺漏 → DENY（不得匿名讀取）。

### 2.4 Store 讀取要分層（P1-2）

第一版的 `store.rows` 把所有 `canonical`／`resource_json` 都 SELECT 並 parse
完才在 Ruby 過濾，所以「不可讀的列連內容都不取」**是假的**。

- **F11** 新增 metadata-first seam：只取 `row_id`／`kind`／`employee_owner_ref`／
  `tenant_id`／`visibility_scope`，**不取** `canonical`／`resource_json`。
- **F12** 授權完成後才以 authorized-ID 取內容。
- **F13** 不可讀的列的內容**從未離開資料庫**。

### 2.5 可觀測性：不准再出現假綠（P1-2 的根因）

- **F14** conformance 模式下 Store **常開 access spy**，記錄每次存取與取了哪些欄位。
- **F15** 斷言「授權失敗時 content access count == 0」—— 直接觀測 store，
  不是只看有沒有拋 `Rejected`。
- **F16** 把 `authorize!` 移到取資料之後**必須 RED**。
  這條是 S4 的正確版本，S4 第一版是假綠。
- **F17** 每一條 F 規則都要有對應的隔離變異，且**變異必須轉紅**。
  沒有紅過的 F 規則不算落地。

## 3. 驗收

每條 F1～F17 一條檢查以上，且各自有轉紅的變異。
15 格決策表**每格**都要有檢查，包含 DENY 的那些格。

## 4. 不在本卡範圍

- 欄位語意不一致（`visibility_scope` 欄位裡放的是 ownership mode）。
  `Contract.visibility_scope_of` 的映射做法 review 已同意保留，
  **另開非阻塞清理卡**。
- A3／A4／A5／A6。本卡只凍結**讀取**授權。

## 5. 已撤除的東西

為避免 B 線接到半成品 authority，第一版的這些已從樹上移除：

```
Runtime#read_rows_with_content   ← 授權演算法錯誤
Runtime#row_readable?            ← 同上
Contract.readers_for             ← 誤用為決策來源
conformance_3a 的 seam 檢查段     ← 含假綠的 S4
```

保留：`Contract.visibility_scope_of`（review 同意）、
`support.rb` 的 manifest 錯因印到 stderr（前輪非阻塞 P2）。

基準回到 A1/A2 GO 的 `3a 33/33`。
