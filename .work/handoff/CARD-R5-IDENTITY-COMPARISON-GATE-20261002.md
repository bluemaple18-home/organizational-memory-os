# CARD｜R5「不得比對 identity 欄位」這條保護的去留

```
status   待 Owner 裁決（HARD STOP，不再做第四版掃描器）
opened   2026-10-02
owner    A 線
blocked  G1 無關；本卡只處理 R5 這一條
```

## 1. 為什麼停

同一條斷言用**同一個形狀**被繞過三次，第四次連誤殺也出來了：

| 版本 | 做法 | 怎麼壞的 |
|---|---|---|
| 1 | 正規式只抓 `==` | `eql?`／`casecmp`／`case-when` 繞過 |
| 2 | Ripper ＋ 運算子清單 | `=~` 繞過 |
| 3 | 反向判定（只允許單純讀取） | **同時壞在兩邊**（見下） |

第 3 版的兩個壞法：

```
false negative   identity[%w[tenant id].join("_")] == "x"
                 動態組 key，沒有字面值可以起步 → 掃描器完全沒啟動
                 （reviewer 實測：加了這個變異 3a 仍 119/119）

false positive   掃整個 define_singleton_method(:call)，於是 B2 合法傳遞
                 旁邊的 binding guard、profile 驗證、rescue 都被當成違規
                 （B2 實測 3a 118/119，交接狀態改為 BLOCKED_BY_A_R5_ASSERTION）
```

**根因**：「有沒有比對某個欄位」要正確回答需要**資料流分析**，不是語法分析。
原始碼層斷言做不到。

而**一個同時漏報又誤殺的斷言比沒有更糟** —— 它給假的信心，又卡住別人的工作。

依 `same-root-cause-third-failure-hard-stop`：停掉 repair 線，交裁決。

## 2. 我已經做的（解現場阻塞）

**撤除那條斷言**，因為它正在卡 B2。撤除的理由寫在
`conformance_3a.rb` 的註解裡，連三次失敗的形狀一起記下來。

**保留真的驗得到的那一條**：

```
R5 mcp_server.rb 不得把 Runtime 回來的 rows 再過濾一次
   （rows.select／reject／filter、rows = rows）
```

那條有明確的語法形狀、**沒有 false positive**，而且就是「第二份 authority」
實際會長的樣子。

反證：

- M8（`rows = rows.select { … }`）→ **仍 RED**
- B2 完整形狀（含 guard／profile 驗證／rescue）→ **不被誤殺**

檢查數 119 → 118（撤掉一條）。**我沒有把它改寫成一條比較寬鬆但同名的斷言** ——
那會讓它在真的壞掉時仍然綠。

## 3. 要 Owner 裁決

| | 選項 | 代價 |
|---|---|---|
| **K1** | **就這樣**（只留 `rows` 不得再過濾）。「不得比對 identity」降級為**設計約定**，寫在卡與 skill，沒有程式在擋 | 誠實但沒有保護。與 G1 同一類：文件層禁止 |
| **K2** | **執行期機制**：Runtime 回傳的 row 包成不可讀 identity 欄位的物件（例如 projection 時就把 identity 欄位剝掉），MCP 拿不到就無法比對 | 真的擋得住，**而且是資料流層面**。但要改 row 的回傳形狀，B1／B2 都要跟著改，屬 `PRODUCT_FIT_TRIGGER` |
| **K3** | 再做第四版掃描器 | **我不建議，而且依規則不該做**。資料流分析不是語法分析能做的 |

### 我的建議：K2，但不是現在

**K2 是唯一真的成立的做法** ——「拿不到就不可能比對」比「禁止比對」強，
而且不需要偵測。做法是 `read_rows_projected` 回傳時就把 `employee_owner_ref`
／`tenant_id` 從 resource 裡剝掉（過濾已經在 Runtime 做完了，MCP 不需要它們）。

但它會改 row 的回傳形狀，**B1 已經 GO、B2 剛 rebase 完**。現在改會讓兩邊重做。

所以我建議：**先 K1 解鎖現場，另開 K2 的卡，在 B2 整合進主線之後再做。**

## 4. 不在範圍

- G1（關帳要帶對答內容）是獨立的卡，不受本卡影響
- 不碰 A3／A4／A5／B4
- 不改 `read_rows_projected` 現在的回傳形狀（那是 K2）
