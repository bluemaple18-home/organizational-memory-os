# CARD｜Personal 讀取 — bounded projection（最小範圍）

```
status      待 Owner 裁決（未開始實作）
opened      2026-10-01
owner       A 線
blocks      B1（personal_memory_read 回內容）
replaces    CARD-PERSONAL-READ-AUTHORITY-SPEC-FREEZE-20261001（已刪除，見 §1）
```

## 1. 為什麼把凍結卡砍掉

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
