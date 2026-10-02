# 每週回顧流程實測 — 觸發／問答／保存／續接

```
status   RESEARCH ＋ 一項最小可回退調整（已執行）
opened   2026-10-02
base     a3dc071
```

全部在**沙箱**做：獨立 HOME、`--no-schedule`、測試資料。
**沒有關閉任何正式週期，沒有改正式排程**（`launchctl list | grep omos` = 0），
真實家目錄無 `~/.omos`。

## 1. 先做你要的第一件事：停止把指紋當門檻

### 盤點（唯一強制點）

```
runtime.rb:280   commit_closeout 裡的 presence.confirm!   ← 唯一強制點
三個入口         cli closeout／cli review done／MCP CloseoutTool 全部匯入它
doctor           能力不足報 FAIL（會讓 setup exit 1）
weekly-review    skill 沒有依賴它
```

**`review done` 就是關帳**，所以那條 gate 確實擋住正常的每週回顧。

### 最小可回退調整（已執行）

改成 **install receipt 明確 opt-in、預設關閉**：

```
closeout_presence_confirmation: true   ← 只有明確這樣寫才啟用
沒有這個鍵／receipt 不存在／JSON 壞掉  → 一律關閉
```

- 關閉時 `user_presence_at` 是 **nil，不是編一個時間** —— 沒發生的事不得在
  結果裡看起來像發生過。
- `doctor` 關閉時**不再報 FAIL**（報「未啟用，關帳不需要指紋」），
  開啟時才報 FAIL。
- **可回退**：要恢復強制只需把預設改回 true，實作與 C1～C7 驗收都還在。

實測：`enabled?` 在無 receipt／無該鍵／壞 JSON 下都回 `false`，
明確 `true` 才回 `true`。

## 2. 你的四個問題

### 現在由什麼觸發？

> **措辭更正（Owner 指定 2026-10-02）**：不得寫成「每週回顧**正常觸發**」。
> 已驗證的只有「**SessionStart 已產生 `additionalContext`**」；
> **AI 是否實際開口待 G6 驗證**。中間那一段（Host 把 context 送進模型、
> 模型因此載入 skill 並開口）**沒有被觀測**。


**兩個不同的東西，不要混在一起：**

| | 做什麼 | 能不能開始對話 |
|---|---|---|
| **launchd 排程**（週五 16:00） | 跑 `review due --notify --scheduled-trigger` → 送 macOS 通知 ＋ 印一行 `OMOS_SCHEDULE_TRIGGER` | **不能。** 它只是通知 |
| **SessionStart hook** | 在 `hookSpecificOutput.additionalContext` 注入待辦提示 | **已驗證到這裡為止**：提示字串產生了。AI 是否因此開口**待 G6 驗證** |

**所以：排程只能留下提示，不能啟動對話。** 這是你要我明確說明的那一點。
對話一定要等使用者下次打開 Host。

**實測的 hook 輸出**（沙箱，origin 改到 2026-09-01 製造欠期）：

```
omos-personal-memory 已綁定此 session（effective_scope=SELF_ONLY）。寫入一律經 Runtime 治理層。
本週（2026-W39）的回顧尚未完成，0 筆待處理；另有 2026-W36、2026-W37、2026-W38 未補。
使用者沒有主動提起時，請先問他要不要現在做這週的回顧。
```

**觸發條件**（`lib/omos/entry/session_start.rb:79-104`）：

1. install receipt 存在，且有 `weekly_review_origin_at`
2. store 檔案存在
3. `ReviewLedger.outstanding` 回非 nil（有欠著的週期）

**全新安裝當天不會提示** —— origin＝安裝時間，沒有欠的週期。
我第一次實測就是這個情況，additionalContext 只有綁定那一句。**那是刻意的**
（「你安裝之前的週期不會算到你頭上」），但容易被誤判成壞掉。

### 在哪裡開始問？（**這一段是推論，不是觀測**）

AI 讀到那段 context → `weekly-review` skill 的 `description` 比對到
「當 SessionStart 提到『回顧尚未完成』」→ 載入 skill → 五步。

**內容來源（實測可取得）：**

```
review due                                   週次、筆數、candidate URN
~/.omos/personal-memory/evidence/<sha>/raw.bin  原文（實測 105 bytes 讀得到）
personal_memory_read                         既有知識（用來比對）
```

模擬「下個 anchor 之後」實測：

```
period=2026-W40  items=1
  dd2fe6462a8f  kind=DECISION  created=2026-10-02T00:34:54Z
  anchor=2026-10-02T16:00:00+08:00  terminal_closeout=false
```

> **item 只有在本期 anchor 之前建立才算待回顧**
> （`review_queue.rb:156`：`next if created > anchor`）。
> 所以剛存的東西要等下一個週五才會被問到。

### ⚠️ 沒有任何程式在強制「必須先問」

skill 自己就寫著（`skills/weekly-review/SKILL.md:26-33`）：

> 這一條目前**沒有程式在擋**…產品目前**無法**阻止你呼叫
> `personal_memory_closeout`。

**所以你的第 4 點目前是「文件層的禁止」，不是機制。** AI 技術上可以不問就
關帳。我沒有把它講成已完成。

為什麼難做成機制：AI 與使用者**共用同一個 shell**，任何 CLI 可達的動作就是
AI 可達（`HUMAN-ONLY-CLOSEOUT-AUTHORITY-RESEARCH` §3.2 有實測）。
唯一跨信任域的既有形狀是 Host 注入的 `_meta.threadId`。

### 使用者確認後存了什麼？

實測（沙箱，直接查資料表）：

```
closeouts          [["urn:omos:personal-memory:review-period:2026-W40", is_terminal=1]]
memory_rows        MemorySupportLink×1、PersonalMemoryCandidate×1
Candidate 狀態      仍是 PROPOSED
final_status       NO_PROMOTION（一律）
user_presence_at   nil（gate 關閉，不編時間）
```

**沒有 Record、沒有 promotion、沒有 verification。** 這符合你的第 4 點
後半：確認後保存的結果**沒有**冒稱已完成 verification／promotion。

存的只有「這個週期已關帳」這一件事實。

### 中斷後如何續接？

**正常路徑沒有「做了一半」的狀態。**

- `ReviewLedger.build_done` 產出的 `final_status` 一律 `NO_PROMOTION`，
  而那是 **terminal**（實測 `terminal: true`）。
- 契約支援非 terminal 的 attempt（`FAILED`）＋ `RETRY`
  （`weekly_closeout_history.rb` 的 `ATTEMPT_KINDS`），
  但**產品的正常路徑不會產生它**。

所以實際的續接機制是：**沒關帳 → 下次 SessionStart 繼續提示**。
我實測看到 W36／W37／W38 一直被列為「未補」。

**不是**「接續到一半的狀態」—— 那個沒有實作。

## 3. 仍未完成的段落（不當成完成）

| | 缺口 |
|---|---|
| **G1** | **沒有機械性保證問答真的發生。** skill 自承沒有程式在擋。你的第 4 點目前只是文件禁止 |
| **G2** | **排程不能啟動對話**，只能通知。使用者不開 Host 就不會有回顧 |
| **G3** | `0 筆待處理` 時也會提示，AI 沒有東西可問 |
| **G4** | **真正的「續接」未實作** —— `build_done` 不產生非 terminal 狀態 |
| **G5** | 全新安裝當天不提示（刻意），但容易被誤判成壞掉；沒有任何輸出說明「現在沒有欠的週期，所以不提示」 |

## 4. 順帶修掉一個我自己造的 B2 阻塞（Owner 要求分開處理）

我的 R5 斷言把「**不得自己比對** tuple」寫成了「**不得提到** `employee_owner_ref`／
`tenant_id`」—— 那會擋住 B2，因為 capture 必須把這兩個值當參數傳給
`Inbox.import_source`（值取自 install receipt）。**傳遞不是比對。**

改成兩條精確的不變量：

```
不得比對 identity 欄位（== / != 與這兩個鍵相鄰）
不得把 Runtime 回來的 rows 再過濾一次（rows.select／reject／filter、rows = rows）
```

反證：

- M8（mcp 自己 `rows.select` 重做 filter）→ **仍 RED**
- B2 形狀的合法傳遞（`owner_ref: identity["employee_owner_ref"]`）→ **不被擋**

**這與 B4 延後是兩件事**，沒有混成「都在等 Owner」。

## 5. 回歸

```text
3a  111/111 PASS｜總檢查 111
3b  46/46   PASS｜總檢查 46
3c  487/487 PASS｜總檢查 487
git diff --check 乾淨
真實家目錄無 ~/.omos；launchctl 無 omos job；本輪沒有跳過任何 Touch ID
```

## 6. 要你參與的測試入口（準備好了）

要親自看一次問答，照這段做（**沙箱，不碰你的正式安裝**）：

```
# 1. 看 hook 實際吐什麼（這就是 AI 會讀到的）
echo '{"session_id":"t1","cwd":"/tmp","hook_event_name":"SessionStart","source":"startup"}' | \
  HOME=/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/e2e/home \
  OMOS_SESSION_STATE_DIR=/private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/e2e/state \
  /Users/matt/Documents/ChatGPT/知識庫-emem-a/product/personal-memory/exe/omos-personal-memory-session-start \
  --host "Claude Code" --runtime-scope-mode EMPLOYEE_PRIVATE
```

**預期**：看到「本週（2026-W39）的回顧尚未完成…請先問他要不要現在做這週的回顧」。

要看完整問答，需要在那個沙箱 HOME 下開一個新的 Host session —— 那一步需要你，
因為我無法替你開一個真的 AI session 並代你回答。
