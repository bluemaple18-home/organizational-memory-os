# A 線 A-seam — 定點 review 交付包（＝ checkpoint-2）

## 鎖定

```
base       33c4f48   A1/A2 repair-03（已 GO）
review     ee7af01   A-seam
branch     cc/emem-a-write-authority
worktree   /Users/matt/Documents/ChatGPT/知識庫-emem-a
```

定點 diff：`git diff 33c4f48..ee7af01`

`traces_to`：Personal permission 不洩漏；Recall 有 citation／freshness／
gap notice（前置：讀得到內容）。

> **這是 checkpoint-2。審過之後 B 線的 B1 解鎖。**

## 1. 交付的 seam

```ruby
Runtime#read_rows_with_content(surface:, owner:, binding:)
```

三件事，順序是硬性的：

1. `authorize!`（surface／binding 合法性）——**不碰 store**
2. 由 binding 的 `effective_scope` 推出可讀的 reader 角色
3. **逐列**比對 owner 與 visibility_scope，不可讀的列**連內容都不取**

**不可讀的列完全不出現在回傳值裡** —— 不回「有這一列但沒權限」，
那本身就是洩漏（等於告訴呼叫端有東西存在）。

### 1.1 B 線要怎麼用

```ruby
# mcp_server.rb 的 ReadTool
rows = MCPServer.runtime.read_rows_with_content(
  surface: MCPServer::SURFACE,
  owner:   <從 install receipt 的 personal_identity 讀>,
  binding: MCPServer.binding
)
```

**B 只呼叫、不得自己濾。** 交付規則 §4.5 明訂，原始碼層斷言會守住
（`mcp_server.rb` 不得出現 ACL／owner／scope 的過濾邏輯）。

## 2. 補掉的缺口

稽核報告指出：現況 `read_rows` **只有 binding check，沒有 row-level
permission filter**。契約的
`capability_safety_floor.invariants.permission_before_retrieval` 要的是
「權限在取資料之前生效」，不只是「呼叫者有 binding」。

## 3. 兩個設計決定，請重點看

### 3.1 `owner:` 必填，而且**不來自 binding**

binding 的欄位由契約鎖死：

```
executor_ref · executor_session_ref · cwd · project_ref · effective_scope
```

我一開始把 `employee_owner_ref` 塞進 binding，被
`PMR_HOST_BINDING_UNKNOWN_FIELD` 擋下——**那是對的**。binding 是 Host 注入的
**session** 身分，不是**人**的身分。

所以 owner 改為必填參數，來源是 **install receipt 的 `personal_identity`**，
由呼叫端（MCP server）讀本機檔案取得，與 `review receipt` 同一個來源。
**模型不經手**：它讀不到那個檔案，也沒有欄位可以填。

> **請確認這個判斷對不對。** 另一種做法是讓 Runtime 自己去讀 receipt，
> 但 Runtime 目前不知道 home 路徑，而且那會讓它多一個檔案系統相依。

### 3.2 `visibility_scope` 欄位裡放的是 ownership **mode**

實作時發現的事實：

```
產品的列      visibility_scope: "EMPLOYEE_PRIVATE"      ← 這是 ownership mode
契約的鍵      visibility_scopes: SELF_ONLY / EMPLOYEE_AND_POLICY_SYSTEM / …
```

契約**本身有映射**：

```
mode_definitions.EMPLOYEE_PRIVATE.visibility_scope        = SELF_ONLY
mode_definitions.COMPANY_MANAGED_PERSONAL.visibility_scope = EMPLOYEE_AND_POLICY_SYSTEM
mode_definitions.SHARED_WORK_CONTEXT.visibility_scope      = WORK_CONTEXT_PARTICIPANTS
```

所以新增 `Contract.visibility_scope_of`，**讀契約轉換，不自己寫對照表**。

> **這是既有的欄位語意不一致**（mode 放在名為 scope 的欄位裡），
> 不是我引入的。請判斷要不要另開卡修正欄位語意，還是維持映射就好。

## 4. 反證（六個全紅）

| | 變異 | 結果 |
|---|---|---|
| S1 | 拿掉逐列過濾（回到只有 binding check） | RED |
| S2 | 缺 `visibility_scope` 改成預設可讀（fail open） | RED |
| S3 | 不比對 owner | RED |
| S4 | 授權移到取資料之後 | RED |
| S5 | `readers_for` 寫死 `["employee_owner"]` | RED |
| S6 | mode→scope 映射寫死 | RED |

S5 第一版是**假綠**：只測 `SELF_ONLY` 時寫死的答案剛好一樣。
補成三個 scope 一起比對才分得出來。

## 5. 另收的非阻塞 P2

repair-03 的 review 指出 manifest 錯因只反映在失敗摘要、沒印到終端。
現在也 `warn` 到 stderr：

```
[manifest] 多了 7 項（新增檢查要更新 manifest）：["A-seam 回得出內容…", …]
```

## 6. 回歸

```text
3a  43/43 PASS｜總檢查 43
3b  46/46 PASS｜總檢查 46
3c  485/485 PASS｜總檢查 485          （有 codex）
3c  482/482 PASS｜總檢查 485，N/A×3   （無 codex）
git diff --check 乾淨
```

**3a 的演進**：26/26 → 30/30 → 32/32 → 33/33（A1/A2 GO）→ 43/43（A-seam）。

> **證據紀律更正**：上一輪我報的 `40/41` 是在**含未提交 A-seam 的工作區**跑的，
> 所以多了 A-seam 的檢查；reviewer 在乾淨樹跑到的 `33/34` 才是對的。
> 本輪的數字全部來自已提交的樹。

## 7. 要求

就 §1～§4 給 GO 或 NO_GO，特別是 §3 的兩個設計決定。

**審過即 checkpoint-2**，請同時確認 B 線可以開始 B1。

本輪**沒有**碰 `contract.rb` 以外的共用檔案、`規格/`、或任何 B 線檔案。
（`contract.rb` 是 A 線單一 writer，本輪只**加**了兩個方法，沒有改既有簽名。）
