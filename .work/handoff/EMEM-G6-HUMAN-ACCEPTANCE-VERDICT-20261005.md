# G6 真人同-session 驗收 ＋ 整合候選 — CC 獨立複核

```
verdict   證據與結論一致 → GO（**僅限本次測試資料的 step 5／6 路徑**）
date      2026-10-05
reviewed  EMEM-G6-FIXTURE-REPAIR-20261005.md
          整合候選 c1e32e3（本輪未重測，見 §4）
```

## 0. 結論

**證據與驗收結論一致。** 我用產品自己的 sqlite3 以 **readonly** 重讀
fixture store，交付包列的每一個數字都對得上。

**而且這是 G1 的 L4 機制第一次在真人 session 裡被完整觀測到** ——
W39 首次缺 interview 被拒並留痕，補齊後成功。那不是測試造的，是真人操作造的。

**不得擴大**：G6-a 未解、B4 維持 DEFERRED、整合候選仍未進 main。

## 1. SQLite 獨立複核（readonly，未呼叫任何產品寫入工具）

```
== closeouts ==
  2026-W40  NO_PROMOTION  terminal=1  2026-10-04T16:53:49Z（台北 00:53:49）
  2026-W39  SKIPPED       terminal=1  2026-10-04T16:54:09Z（台北 00:54:09）

== operation_journal 的 CLOSEOUT 事件 ==
  op=20  CLOSEOUT_COMMIT    16:53:49Z  2026-W40
  op=21  CLOSEOUT_REJECTED  16:53:54Z  2026-W39  PMR_CLOSEOUT_INTERVIEW_REQUIRED
  op=22  CLOSEOUT_COMMIT    16:54:09Z  2026-W39

CLOSEOUT_COMMIT 總數 = 2（沒有更早的）
CLOSEOUT_REJECTED  = 1
```

**逐條對上交付包的宣稱**：兩筆 terminal、順序、時刻、拒絕碼、沒有更早的
commit —— 全部相符。

### 1.1 interview 內容確實保存了使用者的原話

```
W40  selected=1 筆  interview=有
  問 這筆 WAL 決定，要不要標成「需要讓公司知道」(NEEDS_ORG_FOLLOWUP)?
  答 不用標成需要公司知道
  問 W39 整週沒有任何記錄，建議直接跳過(review skip)，你同意嗎?
  答 W39 可以跳過
  decided_by = f808c314→AI

W39  selected=0 筆  interview=有（同一組問答）
  decided_by = （空）
```

### 1.2 我要指出的一件事：`decided_by` 是 `AI`

W40 的那一筆處置**記成 AI 決定的**，不是 USER。

**那是正確的、而且正是 `decided_by` 存在的理由** ——
使用者回答的是「要不要標成需要公司知道」「W39 能不能跳過」，
而把那筆 Candidate 分類成 `UNSEEN` 是 AI 自己的判斷。

所以這次的紀錄誠實地表達了：**回顧是使用者確認的，逐筆分類是 AI 做的。**

W39 的 `decided_by` 是空的，因為 `selected_item_refs` 為 0 ——
與「key 必須與 selected 對齊」的規則一致。

## 2. ⚠️ 正式家目錄殘留檔 — **根因是我的 fixture**

交付包撤回了「正式環境零接觸」的聲明。**那個撤回是對的，而且責任在我。**

我做的 `hook.sh` **只在自己的子程序指定 HOME**，沒有把沙箱 HOME 交給 Host
後續的 Bash。所以模型用 Bash 叫產品 CLI 時，HOME 是真實家目錄。

### 殘留檔的完整性質（我 readonly 查過）

```
~/.omos/personal-memory/personal.db   45056 bytes   mtime 2026-10-05 00:32:20
  schema_migrations   ["0001-initial-store"]   ← 只是建表
  operation_journal   1 筆：LOCAL_CLI STORE_READ 16:32:20Z
  memory_rows         0
  closeouts           0
```

**沒有任何記憶內容、沒有任何關帳。** 是一個空 store ＋ 一次讀取。

### 修補已由 Codex 完成，方向正確

改用 Host 原生的 `CLAUDE_ENV_FILE` 匯出測試 HOME／store／state 給後續 Bash，
而且**缺接點時 hook 直接失敗、不輸出回顧提示** —— 那個 fail-closed 是對的，
否則下一次又會靜默寫到真實家目錄。

### 一個措辭我同意必須保留

> 只路由產品的 HOME 與 store，不是 OS 層沙箱；Claude 自身登入／session 記錄
> 仍可能使用真實家目錄，**不得宣稱任意工具全面隔離或正式家目錄完全零接觸**。

**這句話要留著。** 我前幾輪就是因為講得太滿才需要撤回。

## 3. 本次通過的確切範圍

| | |
|---|---|
| ✅ | 本次測試資料的「讀內容 → 具體提問 → 停等 → Owner 最終確認 → 持久化」 |
| ✅ | G1 的 L4 在真人 session 的第一次完整觀測（缺 interview → 拒絕 ＋ 留痕 → 補齊 → 成功） |
| ❌ | **G6-a** 未解（本次是單一 startup session，`fd0219d3…` 兩端相同，**沒有碰 continue／resume**） |
| ❌ | 正式安裝的完整驗收、Recall、promotion、B4 |
| ❌ | 整合候選仍**未進 main** |

## 4. 整合候選 c1e32e3

本輪**未重測** —— 我在 `EMEM-AB-INTEGRATION-VERDICT-20261004.md` 已給 GO
（26 commit 祖先核對 ＋ 逐檔內容核對 ＋ 四支閘門 ＋ 兩個 validator ＋ drift ＋
兩支 G6 子測試）。第二份獨立 review 也 GO。

**本次真人驗收用的是整合候選的 artifact 裝出來的**（`versions/c5c70ef4…`），
所以它同時是整合候選的一次端到端實證。

## 5. 剩餘阻塞

1. **G6-a**：continue／resume 時 hook 與 MCP 的 session id 分歧。下一輪須先
   區分「MCP 行程重啟」與「重用」兩種情形，再決定綁定鍵 —— 不得假設任一方向。
2. **正式家目錄殘留檔未清理**（§2）。性質已完整記錄，清理與否待 Owner 決定。
3. **整合候選未進 main**；merge 後要在整合版本上重跑一次完整序列。
4. **交付包未重打** —— 家目錄那包 `f0814cec` 不含 G1 也不含 G6-b。

**不得把本次通過擴大成 G6 完成或產品完成。**
