# CARD｜`visibility_scope` 欄位語意不一致 — 清理

```
status   DONE（2026-10-07，repair-02 取得 GO）

## 五輪歷程

```
10/05  卡開出，列三個選項等 Owner
10/07  實作：配對改由 scope_mode 推導
       第 1 輪 NO_GO — 契約同時宣告兩個相反的 authority 方向
                      （舊的 derived_from vs 新的 row_governance_derivation）
       → 升級 Owner。裁決：**以 scope_mode 為準**，配對只是衍生投影
       第 2 輪 NO_GO — canonical_source 只驗非空；說明可靜默消失
       repair-02 → **GO**
```

**我在第 1 輪的交付包說「這不是選擇題」——只對一半。** 合法配對不是選擇題，
但哪一側 canonical 確實未裁決，而那決定權限欄位實際承重在哪裡。

**途中自己抓到 8 處從未執行的斷言**：`assert(condition, message, failures)` 的
第三個參數是收集失敗的容器，我傳了「值」進去，於是失敗被 push 到不會被檢查的
物件上。其中 1 處是前幾輪加的 `requested_path`，一直都沒在跑。
詳見 `EMEM-AUTHORITY-DIRECTION-REVIEW-20261007.md` §2。

## 裁決與做法（2026-10-07，Mainline 自行裁決）

卡上原本列三個選項等 Owner 選。查清楚之後**不需要他選**，因為答案已經寫在
契約裡了：

```
minimal_evidence_package_shape.rb 早就在比對
  package["ownership_mode"]   == mode_definitions[scope_mode]["ownership_mode"]
  package["visibility_scope"] == mode_definitions[scope_mode]["visibility_scope"]
```

**一個 validator 已經假設了推導，而寫入端沒做。** 所以這不是「選哪一套詞彙」，
是「把漏做的推導補上」——等於原本的 P1，但不需要回溯。

而 candidate 本來就有 `applicability.scope_mode = EMPLOYEE_PRIVATE`，
所以配對有來源可推。

### 為什麼不用 Owner 決定「既有列要不要回溯」

那個問題本身是錯的：store 是 append-only，`in_place_record_overwrite` 又是
`correction_flow` 明列的 forbidden，而且 store 真的有 trigger 擋 UPDATE。
**回溯不是一個選項。**

真正要解的是「舊列會不會因此召不回來」。解法是讓讀取端比
**從來沒漂移過的那一個欄位**（`scope_mode` 在舊列與新列都是 EMPLOYEE_PRIVATE），
而不是「讀取端同時接受兩套詞彙」——後者是把漂移永久化。

有一條測試專門鎖這件事：`test_a_legacy_row_is_still_recallable`。
opened   2026-10-01
owner    A 線
source   bounded projection review（reviewer 指定另開）
```

## ⚠️ 2026-10-05 更正：本卡原本的前提是錯的

原本寫「契約本身有映射，所以**不是錯誤，是命名誤導**」。查清楚之後**那個前提
不成立** —— 契約裡有**兩套沒有對齊的詞彙**，而且**沒有任何 validator 檢查
這兩個欄位的值**。

```
ownership_visibility_contract.ownership_modes
  = [EMPLOYEE_CONTROLLED, COMPANY_MANAGED_EMPLOYEE_CONTEXT, JOINT_WORK_CONTEXT]
ownership_visibility_contract.mode_definitions
  = [EMPLOYEE_PRIVATE, COMPANY_MANAGED_PERSONAL, SHARED_WORK_CONTEXT]
  EMPLOYEE_PRIVATE → ownership_mode=EMPLOYEE_CONTROLLED, visibility_scope=SELF_ONLY
ownership_visibility_contract.visibility_scopes
  = [SELF_ONLY, EMPLOYEE_AND_POLICY_SYSTEM, WORK_CONTEXT_PARTICIPANTS]

產品（inbox.rb:184-185）寫入 row 的 governance：
  ownership_mode   = "EMPLOYEE_OWNED"     ← **不在 ownership_modes 的三個值裡**
  visibility_scope = "EMPLOYEE_PRIVATE"   ← **是 mode_definitions 的鍵，不是 scope**
```

### 但這不是「產品寫錯」

`EMPLOYEE_OWNED` **在契約自己的 fixture 裡大量出現**：

```
規格/v0.1/fixtures/personal-memory-runtime-negative-fixtures.json（多處）
規格/v0.1/fixtures/personal-memory-negative-fixtures.json
test/support.rb:203
```

所以 `EMPLOYEE_OWNED` ＋ `EMPLOYEE_PRIVATE` 是 **resource fixture 那一套詞彙**，
而 `ownership_modes` ＋ `visibility_scopes` 是 **ownership_visibility_contract
那一套**。**產品跟的是前者。**

### 為什麼沒被抓到

- resource evaluator 對 governance 子欄位只檢查**存在**，不檢查值
- `minimal_evidence_package_shape.rb:131-132` **會**比對
  `package["ownership_mode"] == mode["ownership_mode"]` 與
  `visibility_scope`，但它驗的是**證據包**，不是 row 的 governance；
  而實際產出的 envelope **根本不帶這兩個欄位**（我查過 `admission` 區塊）

**所以兩套詞彙從來沒有被對齊過，也沒有被檢查過。**

## 本輪已做（A 線範圍內）

移除 `Contract.visibility_scope_of` —— 它是 A-seam 第一版的 mode→scope 映射
helper，唯一呼叫者 `Runtime#row_readable?` 依 K1 裁決撤除後它變成**零呼叫者的
dormant seam**，正是 Owner 在 B4 §2 否決的那種東西。映射本身在契約裡，
D1～D3 重啟時直接讀契約。

四支閘門 ＋ 兩個 validator ＋ drift 全綠。

## 要 Owner 裁決（本卡的真正問題）

**兩套詞彙要對齊成哪一套？** 這不是 A 線能單方面決定的，而且
`inbox.rb` 是 **B 線所有權**。

| | 做法 | 代價 |
|---|---|---|
| **P1** | 以 `ownership_visibility_contract` 為準：產品改寫 `EMPLOYEE_CONTROLLED` ／ `SELF_ONLY` | 要改 `inbox.rb`（B）、`support.rb`、以及**契約自己的 fixture**。既有列的值會與新列不同 |
| **P2** | 以 fixture 那一套為準：把 `EMPLOYEE_OWNED` 加進 `ownership_modes`，並把 `visibility_scope` 欄位改名為 `scope_mode` | 改契約詞彙表，不用改既有資料 |
| **P3** | 維持現狀，只補一條 validator 鎖住「目前實際使用的值」 | 最小，但把不一致固定下來 |

**我不建議 P3** —— 那會讓兩套詞彙永久共存。

**P1 還有一個要先回答的問題**：既有列要不要回溯？（參考 G1 的 J3，Owner 當時
選的是不回溯。）

## 原始內容（前提已更正，保留供對照）

## 事實

產品的列把 **ownership mode** 寫在名為 `visibility_scope` 的欄位裡：

```
列的欄位       visibility_scope: "EMPLOYEE_PRIVATE"       ← 這是 ownership mode
契約的鍵       visibility_scopes: SELF_ONLY /
                                 EMPLOYEE_AND_POLICY_SYSTEM /
                                 WORK_CONTEXT_PARTICIPANTS
```

契約本身有映射，所以目前**不是錯誤，是命名誤導**：

```
mode_definitions.EMPLOYEE_PRIVATE.visibility_scope         = SELF_ONLY
mode_definitions.COMPANY_MANAGED_PERSONAL.visibility_scope = EMPLOYEE_AND_POLICY_SYSTEM
mode_definitions.SHARED_WORK_CONTEXT.visibility_scope      = WORK_CONTEXT_PARTICIPANTS
```

產生這個欄位的地方：`inbox.rb:174`、`test/support.rb:184`。

## 為什麼非阻塞

`Contract.visibility_scope_of` 讀契約做轉換，reviewer 已同意保留
（「映射做法可保留；問題在映射後的授權演算法，不在映射 helper」）。
而授權演算法的部分已在 DEFERRED D1～D3。

## 要做什麼

**不是改欄位名**（那會動到既有列與 receipt 的相容性），而是三者之一，
由 Owner 裁決時決定：

1. **欄位改名**為 `ownership_mode`，與契約的 `ownership_modes` 對齊。
   需要 migration，既有列要能讀。
2. **保留欄位名，補契約註記**，明寫這個欄位承載 mode 而非 scope，
   並要求一律經 `visibility_scope_of` 轉換後才使用。
3. **兩個欄位並存**：`ownership_mode`（新寫入用）與 `visibility_scope`
   （舊列相容）。

## 風險

這個欄位會被 D1～D3 的授權演算法讀。**如果 D1～D3 先落地、本卡後做，
授權邏輯會被寫成依賴誤導的欄位名**，之後改名的成本更高。

建議在 D1～D3 重啟之前處理，但**不阻塞目前任何工作**。
