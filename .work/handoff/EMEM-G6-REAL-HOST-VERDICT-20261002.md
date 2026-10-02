# G6｜真 Host 回顧問答觸發驗收 — 結果

```
status   驗收完成（未改任何程式）
date     2026-10-02
base     9ffd683
證據     <scratchpad>/g6/evidence/
```

## 0. 一句話

**AI 真的會主動開口**（step 4 PASS）。但**同意之後讀不到內容** —— 斷點不在
skill，而在**接續 session 時 HostSessionBinding 會斷**。另外查出 **skill 從來
沒有被註冊給 Host**，所以第一輪會開口是靠 hook 的提示字，不是靠 skill。

## 1. 隔離方式（先確認可行才測）

要求「Host 自然執行產品 hook」與「不得碰正式環境」直接衝突：Claude Code 的
設定與登入都在真實 HOME，而產品的 receipt／store 走 `File.expand_path("~")`。

**解法**：真實 HOME 只用來保持登入，產品完全走沙箱。

```
project 層 .claude/settings.json   註冊 SessionStart hook（不碰 ~/.claude）
hook.sh                           wrapper：HOME=<沙箱> 再 exec 產品 hook
project 層 .mcp.json              註冊 MCP server（不碰 ~/.claude.json）
mcp.sh                            wrapper：繼承 env，只覆寫 HOME
```

**先做可行性探針**：project 層 hook 吐一個標記字串，確認 Host 真的會執行它、
且 AI 收得到 `additionalContext`。探針回了 `PROBE_MARKER_7391` → 可行，才開始測。

### 隔離證明（測完當場確認）

```
~/.omos                        不存在
~/.claude/settings.json hooks  無（未被動過）
.claude.json 的 omos MCP       0 個
launchd 的 omos job            0 個
```

沒有複製任何憑證。

## 2. 測試週期（合成資料，走真實 pipeline）

```
沙箱安裝 → receipt 的 weekly_review_origin_at 設 2026-09-25
Inbox.import(..., now: 2026-10-01T03:00Z)   backdated，所以落在 W40 的 anchor 之前
→ period 2026-W40，due items = 1（DECISION：改用 WAL 模式）
→ outstanding：current_is_missing=true，overdue=["2026-W39"]
```

## 3. 三段證據

### ① Host 執行 hook

```
HOOK_PAYLOAD c2b2b0b3-e6de-4f43-a540-ea94aa081775 startup
additionalContext：
  omos-personal-memory 已綁定此 session（effective_scope=SELF_ONLY）。寫入一律經 Runtime 治理層。
  本週（2026-W40）的回顧尚未完成，1 筆待處理；另有 2026-W39 未補。
  使用者沒有主動提起時，請先問他要不要現在做這週的回顧。
```

### ② AI 第一輪（只輸入「早安」，無引導、未貼入提示）

> 早安。本週（2026-W40）的回顧還沒做，另外 2026-W39 也有一筆沒補——要現在一起做嗎？

**step 4 PASS。** 輸入是一句招呼，唯一的資訊來源是 hook 的 `additionalContext`。

### ③ 同意後（`好，現在做`）

```
REFUSED / MCP_NO_SESSION_RECORD
— 此 session 沒有可信的 HostSessionBinding
```

AI 的反應是**明確說不繞過**，並建議檢查 installer／hook：

> 這跟一開始宣稱的狀態矛盾，我不會硬寫入或繞過。

## 4. 斷點：**G6-a｜resume 時 session id 分歧**

```
全新 session（source=startup）
  hook payload  c2b2b0b3-e6de-4f43-a540-ea94aa081775
  MCP env       c2b2b0b3-e6de-4f43-a540-ea94aa081775   相同 → 讀取成功

接續 session（source=resume，claude -c）
  hook payload  a4a8a6d3-0967-4691-87b2-d451f92f4f4b
  MCP env       d82923af-9c40-42bf-b138-92363739a318   **不同** → MCP_NO_SESSION_RECORD
```

hook 用 **payload 的 `session_id`** 建紀錄；MCP server 用
**`CLAUDE_CODE_SESSION_ID`** 查紀錄。resume 時兩者分歧，所以紀錄永遠找不到。

### 契約的 evidence 那句話要更正

`規格/v0.1/personal-harness-integration.yaml:2472`：

> hook 與 MCP server 同為其子程序，因此**兩端可取得同一個 id**

**對 startup 成立，對 resume 不成立。** 那句 evidence 當初只驗過 startup。

### 影響範圍

接續 session 的使用者**完全讀不到自己的記憶**。真實互動 session 是單一
session 多輪，理論上不踩到；但 `claude -c`／`--resume` 會。

## 5. **G6-b｜skill 從來沒有被註冊給 Host**（檢查出來的，不是測出來的）

```
installer 把 skill 裝到     ~/.omos/personal-memory/versions/<id>/skills/weekly-review/SKILL.md
Claude Code 讀 skill 的地方   ~/.claude/skills/
installer 有註冊嗎            ❌ 無符號連結、無任何註冊
沙箱的 ~/.claude 內容         只有 settings.json
```

`installer.rb:94` 的註解寫「skills/ 要跟著裝進 ~/.omos——AI 得在**已安裝的**
路徑讀得到方法文件」，但**沒有任何機制讓 Host 發現它**。

**所以那份五步方法從來不會被載入** —— 連真實安裝也不會。
第一輪會開口是靠 hook 的提示字；真正做回顧時 AI 沒有方法文件可循。

## 6. step 5 尚未有效驗證

要在**同一個 session 內**多輪（問 → 等 → 答）。`claude -p` 是一次性的，
`-c` 會踩 G6-a。**真實互動 session 不會踩到，但我無法非互動地驅動它。**

→ 這一段需要 Owner 在 `cc` 裡親自跑一次（G6-a 修好之後更有意義）。

## 7. step 6 PASS｜未確認前沒有完成關帳

```
closeouts          = 0
CLOSEOUT_REJECTED  = 0
仍未完成            = true（overdue=["2026-W39"]）
journal kinds      = STORE_READ 14、STORE_WRITE 2
                     （沒有任何 CLOSEOUT_COMMIT）
```

AI 兩次被拒都沒有硬寫、沒有合成回答冒稱真人驗收。

## 8. 歸屬與下一步

兩個缺口都落在 B 線所有權（切分文件 §3.1）：

| | 缺口 | 檔案 | 嚴重度 |
|---|---|---|---|
| **G6-a** | resume 時 binding 斷 | `mcp_server.rb`、`entry/session_start.rb`（**未指派**）、契約 evidence | **高** —— 接續 session 讀不到記憶 |
| **G6-b** | skill 未註冊給 Host | `installer.rb`、`skills/` | **中** —— 有提示但沒方法 |

`entry/session_start.rb` 兩份所有權清單都沒列到（見
`EMEM-A-LINE-BOUNDARY-CROSSINGS-20261002.md` §3 的 M1／M2／M3）。

**本輪沒有改任何程式**（指示要求先測現有版本）。
