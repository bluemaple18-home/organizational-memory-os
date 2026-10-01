# Bounded projection（R1～R6）— 定點 review 交付包

## 鎖定

```
base       0c2d691   兩卡（Owner 已簽核）
review     b8b7fed   實作
branch     cc/emem-a-write-authority
worktree   /Users/matt/Documents/ChatGPT/知識庫-emem-a
卡         CARD-PERSONAL-READ-BOUNDED-PROJECTION-20261001（OWNER_SIGNED）
```

定點 diff：`git diff 0c2d691..b8b7fed`（8 檔，+321/-30）

`traces_to`：Recall 有 citation／freshness／gap notice（前置：讀得到內容）。

> 本輪**不含** D1～D5（Owner 簽核明訂不得順帶實作）。

## 0. 先講我上一版講錯、這一版已更正的事

| A-seam v1 的宣稱 | 實際 | 本版 |
|---|---|---|
| 「不可讀的列**連內容都不取**」 | `store.rows` 會 SELECT 並 parse 全部 `resource_json` | 改成如實描述「**取出後** bounded projection」，並在原始碼註解寫明內容確實被取出過 |
| 「S4 RED」（授權順序） | 不可重現，是假綠 | 本版**不宣稱**授權順序是本卡的保護。R6 只驗「非法 surface／binding 會被既有授權拒絕」 |
| 「審過即 checkpoint-2」 | 未到達 | 本版不做這個宣告 |

## 1. 交付的 seam

```ruby
Runtime#read_rows_projected(surface:, identity:, binding:)
```

`identity:` 收**完整 tuple**（`employee_owner_ref` ＋ `tenant_id`），
不拆成兩個參數 —— A-seam v1 只收 `owner:`，tenant 邊界就是這樣漏掉的。
來源是 install receipt 的 `personal_identity`。

**定性**：取出後的 bounded projection，**不是** database-level row
authorization。過濾的用途是 **bounded integrity guard**（防 store 被汙染或
誤併），**不是**多租戶隔離。

**一個刻意的取捨**：Runtime 只檢查 identity **兩欄是否齊備**，不重做形狀驗證。
形狀在 install 時由 `normalized_identity` 用 `Inbox::OWNER_REF`／`TENANT_ID`
驗過；Runtime 再驗一次會是第二份規則，而且 `require` Inbox 會形成循環。
R4 的條文正是「任一欄缺漏即拒絕」。

## 2. B 線要怎麼用

```ruby
rows = MCPServer.runtime.read_rows_projected(
  surface: MCPServer::SURFACE,
  identity: MCPServer.identity,     # build 時由 load_identity! 從 receipt 載入
  binding: MCPServer.binding
)
```

**projection 只留在 Runtime。** `mcp_server.rb` 不得自己比對 tuple ——
那會是第二份 authority，已有原始碼層斷言守住（M8 反證）。

## 3. 驗收與反證

| | 條件 | 檢查 | 反證 |
|---|---|---|---|
| R1 | 同 owner＋同 tenant | 取得內容（Runtime ＋ **ReadTool 實際回覆**兩處） | M1／M9 RED |
| R2 | 不同 owner | 不回 | M1／M3 RED |
| R3 | 同 owner、不同 tenant | 不回 | M2 RED |
| R4 | identity 任一欄缺漏 | 拒絕（含空白字串、非 Hash） | M5／M6 RED |
| R5 | schema 不暴露 owner／tenant | 三處：ReadTool、**所有** tool、`mcp_server.rb` 不得比對 tuple | M7／M8 RED |
| R6 | 非法 surface／binding | 由既有授權拒絕 | — |

**十個變異全部 RED**：

```
M1  不過濾                          M6  identity 非 Hash 放行
M2  只比 owner（tuple 被拆開）        M7  schema 暴露 owner
M3  只比 tenant                     M8  mcp_server 自己重做 filter
M4  非 Hash 的 resource 放行         M9  回覆不含 resource
M5  identity 缺漏不拒絕              M10 沒 identity 時降級成讀全部
```

### 3.1 兩個我自己先抓到的假綠 —— 請重點複驗

上一輪的根因是「**宣稱的保護，斷言沒有真的去看那件事**」。這一輪我跑變異時
自己踩到兩次，都已補成可觀測：

- **M4** `return true unless res.is_a?(Hash)` 原本不轉紅 —— 樹上**沒有**
  `resource` 非 Hash 的列可觀測。補法：在**獨立 store** 繞過 `write_row`
  直插畸形列（`[]`、缺 owner／tenant 各一），**並加對照組**（同一 store 裡
  tuple 相符的列仍回得出來），證明不是整個讀取壞掉才過。
  獨立 store 的理由：插進主 store 會污染後面走 evaluator 的檢查。
- **M9** ReadTool 回覆去掉 `resource` 原本不轉紅 —— R1 只驗 Runtime seam，
  **沒有人看 MCP 的實際回覆**。補法：設好 `MCPServer.runtime/binding/identity`
  後直接讀 `ReadTool.call.content.first[:text]`。

## 4. 我自己引入又修掉的沙箱洩漏，請一併複驗

`load_identity!` 用 `File.expand_path(Installer::RECEIPT_PATH)`，那是
**process 級**路徑。而 `Support::MCPClient` 與 3c 的 standalone 段**都沒有設
`HOME`** —— 所以 spawn 出來的 server 會去讀**執行者真實家目錄**的 receipt。

我這台沒有 `~/.omos`，所以症狀只是 FAIL；**在有正式安裝的機器上，conformance
會讀到真人的身分**。

修法：

- `MCPClient#initialize` 的 `home:` 改為**必填**（理由與 `run_session_start`
  相同，該處註解已記過同一個坑）
- 3c standalone 段的 `env` 補 `"HOME" => home`
- `FakeHome.seed` **不種** install receipt —— 3c 有測試刻意要「沒有任何身分
  來源」（`INBOX_OWNER_IDENTITY_REQUIRED`、「沒有 receipt 就 rollback」），
  種進 `seed` 會把它們弄綠。改成呼叫端明確 `seed_install_receipt`

## 5. 行為變更，請判斷要不要另開卡

install 時 `personal_identity` 是**可選的** —— `installer.rb` 明寫
「nil 是合法狀態：沒設定過就是沒設定過，import 會當場要求補上，不會猜」。

本版之後，**沒帶 `--owner/--tenant` 安裝的人讀不到內容**（會收到
`MCP_MISSING_INSTALL_IDENTITY`）。

緩解：交付的 `INSTALL.md` 的 `setup` 一律帶這兩個參數，**Lettie 與 Wen 的
安裝不受影響**（已確認 INSTALL.md:56／100／278 三處）。

> 要不要把 identity 改成 install 必填，不在本卡範圍，請裁決。

## 6. 回歸

```text
3a  52/52 PASS｜總檢查 52
3b  46/46 PASS｜總檢查 46
3c  485/485 PASS｜總檢查 485          （有 codex）
3c  482/482 PASS｜總檢查 485，N/A×3   （無 codex）
git diff --check 乾淨
真實家目錄：無 ~/.omos
```

`3a` 演進：33/33（A1/A2 GO）→ 52/52。

## 7. 仍未完成

- **A3／A4 之前 Record 仍可被偽造**，`conformance_3a` 的
  `【已知缺口 A3 未完成】` 具名記著。
- **checkpoint-1 要重新對基準**：`support.rb` 本輪又改了簽名
  （`MCPClient` 的 `home:` 必填、新增 `seed_install_receipt`、
  `Fixtures::TENANT` 常數）。
- 本輪**沒有**碰 `規格/`、`contract.rb`、或任何 B 線檔案。

## 8. 要求

就 §1～§5 給 GO 或 NO_GO，重點在 §3.1（兩個假綠的補法夠不夠）與 §4
（沙箱洩漏是否真的收乾淨）。

審過即 **checkpoint-2**，B1 可開始。
