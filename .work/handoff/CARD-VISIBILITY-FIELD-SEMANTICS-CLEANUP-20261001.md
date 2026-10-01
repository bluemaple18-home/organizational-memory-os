# CARD｜`visibility_scope` 欄位語意不一致 — 清理

```
status   OPEN（非阻塞）
opened   2026-10-01
owner    A 線
source   bounded projection review（reviewer 指定另開）
```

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
