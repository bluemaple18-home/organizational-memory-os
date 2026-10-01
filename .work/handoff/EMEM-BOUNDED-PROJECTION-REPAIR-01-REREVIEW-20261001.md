# Bounded projection repair-01 — 定點 re-review 交付包

## 鎖定

```
base       0c2d691   兩卡（Owner 已簽核）
review_01  b8b7fed   第 1 版（NO_GO，P1×1，immutable）
delivery   0db60e2   第 1 版交付包（immutable）
repair_01  <本次>
worktree   /Users/matt/Documents/ChatGPT/知識庫-emem-a
```

定點 diff：`git diff 0db60e2..HEAD`（2 檔）

## 1. 你的 P1 成立

我宣稱「重用既有 `read_rows`」，實際自己寫了 `authorize!` ＋ `store.rows`，
**繞過 `read_rows` 的 `STORE_READ` journal** —— B1／MCP 的所有讀取從
operation journal 消失，而且回歸仍然全綠，因為既有 oracle 只驗
「已存在的 entry 合法」，不要求某次呼叫一定留下 entry。

**這是同一根因第三次**，而且是我在 §3.1 主動請你找的那一個：
**宣稱的事，斷言沒有真的去看**。

照你的最小修法：

```ruby
def read_rows_projected(surface:, identity:, binding: nil)
  tuple = identity_tuple!(identity)
  read_rows(surface: surface, binding: binding)
    .select { |row| row_identity_matches?(row, tuple) }
end
```

tuple 先建（純驗證、不碰 store），再走 `read_rows`（授權→讀取→journal），
最後才 projection。

## 2. 兩個觀測點（journal 增量，不看原始碼長相）

```
合法 projected read 留下一筆 STORE_READ（證明真的走過 read_rows）
被拒絕的 projected read 不留 STORE_READ（三種拒絕各一次）
```

第二條涵蓋非法 surface、缺 binding、identity 缺漏三種，各呼叫一次後
比對增量為 0 —— **沒有真的讀成功的事不該進 journal**。

## 3. 反證

| | 變異 | 結果 |
|---|---|---|
| **M11** | **退回第一版**：自己 `authorize!` ＋ `store.rows` | **RED**｜`合法 projected read 留下一筆 STORE_READ` |
| **M12** | identity 驗證移到 `read_rows` **之後**（失敗仍留 journal） | **RED**｜`被拒絕的 projected read 不留 STORE_READ` |

M12 是我自己加的：你的修法把 tuple 放在前面，M12 驗證那個順序**有被鎖住**，
不是剛好寫對。

**既有反證重跑**，確認沒有被這次改動弄成假綠：
M1（不過濾）、M2（只比 owner）、M4（非 Hash 放行）、M5（identity 缺漏不拒絕）
—— **全部仍 RED**。

## 4. 回歸

```text
3a  54/54 PASS｜總檢查 54          （上一版 52/52，本輪 +2 觀測點）
3b  46/46 PASS｜總檢查 46
3c  485/485 PASS｜總檢查 485        （有 codex）
3c  482/482 PASS｜總檢查 485，N/A×3 （無 codex）
git diff --check 乾淨
真實家目錄：無 ~/.omos
```

## 5. 本輪沒有碰的事

- 沒有開 D1～D5
- 沒有碰 `規格/`、`contract.rb`、`mcp_server.rb`、或任何 B 線檔案
- 沒有新開卡

你上一輪已判定足夠的三項（M4 獨立畸形 store ＋對照組、M9 直讀 ReadTool
回覆、沙箱洩漏收乾淨）本輪**未改動**。

## 6. 要求

只定點重審這一個 journal P1。審過即 **checkpoint-2**，B1 可開始。

§7 提醒：`support.rb` 本輪**未再改動**（上一輪改過簽名：`MCPClient` 的
`home:` 必填、新增 `seed_install_receipt`、`Fixtures::TENANT`）。
checkpoint-1 仍需以 `b8b7fed` 重新對基準。
