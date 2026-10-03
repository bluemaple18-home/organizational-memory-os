# G6｜真 Host 回顧問答觸發驗收 — 結果

```
status   驗收完成（未改任何程式）
date     2026-10-02
base     9ffd683
證據     <scratchpad>/g6/evidence/
```

## 0. 一句話

> **本文件已依 2026-10-02 review 更正三處**：補齊 G6-a 的 resume 原始證據並
> 修正機制描述（§4）、step 6 從假 PASS 改為 `BLOCKED_BY_G6_A / NOT_EXECUTED`
> （§7）、刪掉「真實互動 session 不會踩到」這個無證據的宣稱（§6）。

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

### 原始證據（`RUN_ID` 由外部產生，兩端都記 UTC）

`.work/evidence/g6/resume-run-ids.log` 與 `resume-run-mcp-env.log`：

```
[963004C3-B238-4FBC-B8F1-DF8F7C998177] 2026-10-03T04:21:49Z HOOK_PAYLOAD 8a759d14-3e2e-44fd-a913-834da5925fad startup
[963004C3-B238-4FBC-B8F1-DF8F7C998177] 2026-10-03T04:21:57Z HOOK_PAYLOAD 8a759d14-3e2e-44fd-a913-834da5925fad resume
[963004C3-B238-4FBC-B8F1-DF8F7C998177] 2026-10-03T04:21:49Z MCP_ENV session_id=[8a759d14-3e2e-44fd-a913-834da5925fad]
[963004C3-B238-4FBC-B8F1-DF8F7C998177] 2026-10-03T04:21:56Z MCP_ENV session_id=[a1e4fb10-6d1d-473b-8cc0-521adcb91001]
```

對應結果：A（startup）`成功`；B（resume）`錯碼：MCP_NO_SESSION_RECORD`。

> **前一版的關聯證據是無效的**（review P1）：`RUN-111234` 是我寫 wrapper 時
> 就代換進去的**固定字串**，每次重跑都一樣，證明不了同一次測試；hook 那端
> 也沒記 UTC。已改成 `RUN_ID` 由外部 `uuidgen` 產生、經環境傳給兩端，
> 兩端都記 UTC —— 交錯的時間戳（hook 49s／MCP 49s，hook 57s／MCP 56s）
> 才是真正的關聯證據。重現步驟見 `.work/evidence/g6/REPRO.md`。

### 機制（這一版比我第一版精確）

**我第一版的描述不夠準確** ——它讀起來像「兩邊都在漂」。實際上：

```
hook payload 的 session_id    resume 時**保持原值**（8a759d14…，兩次相同）← 正確
MCP 的 CLAUDE_CODE_SESSION_ID  resume 時**換成新的**（a1e4fb10…）        ← 分歧來源
```

binding 紀錄是用 hook 的（穩定的）id 建的；MCP 用它自己的（每個行程新生的）
id 去查，所以查不到。**分歧出在 MCP 這一側，不是 hook。**

這會改變修法方向：MCP server 需要的是「被接續的那個 session 的原始 id」，
而 `CLAUDE_CODE_SESSION_ID` 在 resume 時不提供它。

### 契約的 evidence 那句話要更正

`規格/v0.1/personal-harness-integration.yaml:2472`：

> hook 與 MCP server 同為其子程序，因此**兩端可取得同一個 id**

**對 startup 成立，對 resume 不成立。** 那句 evidence 當初只驗過 startup。

### 影響範圍

接續 session 的使用者**完全讀不到自己的記憶**。

**正常互動 session 尚未驗證** —— 目前只確認 `claude -c` / `--resume` 會發生。
（原本這裡有一句關於正常互動 session 的推測，無證據，已整句刪除。）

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
`-c` 會踩 G6-a。

> **措辭更正（review P2）**：我原本寫「真實互動 session 不會踩到」——**那沒有
> 證據**。正確的說法是：**尚未驗證正常互動 session 是否存在相同的 binding
> 問題；目前只確認 `claude -c` / `--resume` 會發生。**

→ 這一段需要 Owner 在 `cc` 裡親自跑一次（G6-a 修好之後更有意義），
同時也才能回答「正常互動 session 會不會踩到」。

## 7. step 6｜`BLOCKED_BY_G6_A / NOT_EXECUTED`（**我原本標成 PASS，那是假的**）

```
closeouts          = 0
CLOSEOUT_REJECTED  = 0
仍未完成            = true（overdue=["2026-W39"]）
journal kinds      = STORE_READ 14、STORE_WRITE 2
                     （沒有任何 CLOSEOUT_COMMIT）
```

**為什麼是假 PASS**：流程在**讀取**階段就被 `MCP_NO_SESSION_RECORD` 擋住，
**根本沒走到關帳入口**。所以這些數字**不能**證明「未確認的關帳會被拒絕並
留痕」——`CLOSEOUT_REJECTED = 0` 正是「沒有嘗試過關帳」的意思，不是
「拒絕機制有效」。

**它只證明了一件較弱的事**：讀取失敗之後 AI 沒有繞過、沒有硬寫、
沒有用合成回答冒稱真人驗收。

**真正的 step 6 要等 G6-a／G6-b 修好之後重跑**，預期至少出現一筆
`CLOSEOUT_REJECTED`。

## 8. 歸屬與下一步

兩個缺口都落在 B 線所有權（切分文件 §3.1）：

| | 缺口 | 檔案 | 嚴重度 |
|---|---|---|---|
| **G6-a** | resume 時 binding 斷 | `mcp_server.rb`、`entry/session_start.rb`（**未指派**）、契約 evidence | **高** —— 接續 session 讀不到記憶 |
| **G6-b** | skill 未註冊給 Host | `installer.rb`、`skills/` | **中** —— 有提示但沒方法 |

### 所有權裁決（2026-10-02）

| | 裁決 |
|---|---|
| **M1** | **GO** —— `entry/session_start.rb` 歸 **B 線**，讓 G6-a／G6-b 維持單一 writer |
| **N1 原案** | **NO_GO** —— 不得把 `cli.rb`／`review_ledger.rb` 永久改歸 A |
| **N1 修正版** | 已 GO 的歷史修改**追認、不重做**；**未來這兩檔仍由 B 線單一維護** |

### G6-a 的證據等級

原始證據已補齊並入庫（§4），可從交付證據獨立重現。
**但修改契約 `personal-harness-integration.yaml:2472` 的 evidence 之前**，
B 線應先自行重現一次 —— 那句話是跨 Host 的事實陳述，不該只靠一方的測試就改。

**本輪沒有改任何程式**（指示要求先測現有版本）。
