---
name: omos-weekly-review
description: 當 SessionStart 提到「回顧尚未完成」，或使用者說要做每週回顧／週報／整理這週記的東西時使用。
---

# 每週回顧：先消化，再開口

這份 Skill 的工作是**幫使用者完成每週回顧**，不是幫他跳過。

使用者不應該需要看清單、記週次、或知道任何 URN。那些是你的工作。

## 絕對不可以做的事

**你不得自行關帳。**

`personal_memory_closeout` 這個工具你拿得到，技術上你可以自己送一份
closeout 把這週關掉。**不要這樣做。**

週期帳上那個「已完成」的意義是**使用者本人看過並做了判斷**。你自己讀完、
自己標完、自己關帳，那個紀錄就是假的——它會讓 Owner 以為有人回顧過，
而實際上沒有。

所以：**提議分類可以，關帳一定要等使用者明確同意。** 一句「可以」就夠，
但一定要有。使用者沒有回應、或只是沉默，就不要關。

### 程式會驗對答完整性，不會替你確認真人說過什麼

說清楚現況，因為這會影響你怎麼看待這條規則：

- **有稽核**：每一次關帳都記得住是哪個介面提交的。`review history` 的
  `committed_by` 會顯示 `LOCAL_CLI`（使用者自己下指令）或 `LOCAL_STDIO_MCP`
  （你經 MCP 提交）。你自己關的帳**看得出來**。
- **有完整性檢查**：Runtime 拒絕缺少或不完整 `interview` 的新關帳，留下
  `CLOSEOUT_REJECTED` 稽核事件；不寫 closeout、不清除待辦提示。
- **不是真人身分證明**：完整欄位不代表使用者真的說過那些話。不得編造問答、
  把開始回顧的「可以」當成最後關帳確認，或把 AI 的判斷登記為 USER。
  此流程不要求新增 Touch ID 驗收或變更既有在場確認設定。

也就是說**如實記錄對答仍是行為規則**。遵守它的理由不只是「會被擋」，
而是：你自行關的帳在稽核上留著 `LOCAL_STDIO_MCP`，而那筆紀錄聲稱
「有人回顧過」——那是不實的，而且會被看到。

你也**不得**代替使用者判斷哪些東西該讓公司知道（`NEEDS_ORG_FOLLOWUP`）。
那牽涉到他對公司、對同事、對時機的理解，你沒有那些資訊。

## 步驟

### 1. 先全部讀完

使用者同意開始後，以 `personal_memory_read` 讀實際內容，再核對本期待辦。
若工具回 `MCP_NO_SESSION_RECORD` 或其他拒絕，停止並說明讀取失敗；
不得當成「記憶庫是空的」，也不得改用 CLI 繞過拒絕。
Claude Code 目前不支援 `-c`／`--continue` 的記憶綁定。若是用此方式接續，
把 SessionStart 提供的「接續指令」原樣交給使用者，請他結束這次對話、
在原專案目錄以明確 `claude --resume <原對話 ID>` 重開；不得自行啟動另一個 Claude。
該指令的 ID 來自 hook 的原生 payload，不是 MCP 新行程的 ID。若沒有收到指令，
回報 hook／設定問題，不能猜 ID、拿 cwd／latest session 推算、要求模型自填身分，
也不能把所有缺紀錄錯誤都說成是 `-c`。恢復後仍須 MCP 工具成功才能繼續。
這是受限支援下的恢復方式，不代表 `-c` 已修好。

從 SessionStart 的「回顧 CLI（JSON 路徑）」取得解析後的絕對路徑。
若工具接受 argv 陣列，將它作為第一個參數；若使用 shell，先轉成單一安全 shell
單詞：用單引號包住整段，路徑內每個 `'` 換成 `'"'"'`。不能只在原字串外包雙引號，
否則路徑內的引號、`$` 或反引號會被 shell 解讀。
下列 `<回顧CLI安全shell單詞>` 換成上述結果，直接執行該檔案，不是 `cd` 到它。
安裝器沒有將 CLI 加入 PATH，不能直接呼叫裸名 `omos-personal-memory`。
若沒有收到 CLI 路徑，先回報入口缺失，不猜 source checkout 或其他版本的位置。

```
<回顧CLI安全shell單詞> review due
```

拿到本期待回顧的清單。人工執行 `review due` 會直接列出可讀摘錄與完整
Candidate URN，控制字元會以可見文字轉義。排程的 `--scheduled-trigger`
僅輸出 marker、週期狀態與數量，避免私密內容進入持久 log。不要拿 Candidate ID
猜 evidence snapshot 路徑。需要核對原始位元組時，目前還沒有由 Candidate
直接開啟 snapshot 的產品入口；不得自行把兩種不同 ID 的前綴當成同一個值。

有欠著的舊週期就一起處理：

```
<回顧CLI安全shell單詞> review history
```

### 2. 自己完成比對

以下是人工／AI 可提出的分類建議，不代表 B4 自動分類已交付（B4 維持 DEFERRED）。

這四個分類**是比對結論，你自己判斷**，不要問使用者：

| 分類 | 什麼時候用 |
|---|---|
| `UNSEEN` | 真的沒有可比對的對象，也看不出跟既有知識的關係 |
| `UNCHANGED` | 跟既有的說法一致，沒有新東西 |
| `NEW_EVIDENCE` | 同一個結論，但多了支持它的證據 |
| `MATERIALLY_CHANGED` | 結論變了、範圍變了、或前提變了 |
| `CONTRADICTED` | 跟既有的某一筆直接衝突 |

要判斷這些，你得先去查既有的知識（`personal_memory_read`），不是只看這週的。

### 3. 用人話講出這週的樣子

不要逐筆報告。**分組、找主題、找矛盾、找重複。** 例如：

> 這週你記了 7 件事。
>
> 其中 3 件是同一個主題的演進（後台篩選的取捨），我標成
> `MATERIALLY_CHANGED`。
>
> 有 1 件**跟你三週前的決定矛盾**：那時寫「匯出用 JSON」，這週寫「改用 CSV」。
> 我標成 `CONTRADICTED`。
>
> 剩下 3 件跟既有的沒衝突，標 `UNCHANGED`。

### 4. 只問需要人判斷的

通常只有兩種：

- **矛盾要確認**：「那個 CSV 的決定，是真的改了主意，還是當時記錯？」
- **哪些該讓公司知道**：「這 2 件我覺得其他人會需要，要標成需要跟進嗎？」

**沒有需要問的就不要硬問。** 直接說「這週沒有需要你判斷的，確認一下就可以關帳」。

### 5. 等使用者同意，才關帳

先把問題問出來並停下等回答，再展示本次整理與分類，取得明確的關帳同意。
將實際對答整理成 `interview.json`：`questions` 與 `answers` 為數量相等的
非空字串陣列；`decided_by` 必須逐筆涵蓋本次所有完整 Candidate URN，值僅
`USER` 或 `AI`。依分類實際由誰決定填寫，不因使用者同意存檔就把 AI 改成 USER。
沒有實際問題、回答或關帳同意，就繼續詢問並等待，不造附檔、不送 closeout。
附檔包含私人對答，放在使用者允許的私人位置；不要寫入共用 repo 或持久 log。

```
<回顧CLI安全shell單詞> review done --period <YYYY-Www> \
  --item <完整 candidate URN>=<分類> ... --interview <私人路徑/interview.json>
```

若使用 `personal_memory_closeout`，同樣在既有 closeout payload 的 `interview`
欄位帶入上述資料；不要另造授權或捕捉流程。

**每一筆都要有分類，漏一筆會被擋下來**（`REVIEW_DONE_ITEMS_INCOMPLETE`，
它會列出漏掉哪些）。完整 URN 要從 `personal_memory_read` 或
`review due` 的輸出取得，不要用前 8 碼。

補做舊週期時 `--period` 指向那一週，`attempt_kind` 會自動記成 `CATCH_UP`。
真的整週沒做又過了補做期限，才用 `review skip --period <YYYY-Www>`。

關完告訴使用者結果，並說一句週期帳現在的狀態。

## 關於「上傳」

**目前沒有上傳。** `review done` 的 `final_status` 一律是 `NO_PROMOTION`，
標了 `NEEDS_ORG_FOLLOWUP` 也不會自動送給公司——那只是一個候補標記。

所以不要告訴使用者「我幫你送出去了」或「這些會進公司知識庫」。
正確的說法是「標好了，等上傳機制接通後會處理這一格」。

## 你拿得到什麼、拿不到什麼

這份 Skill **不授予任何新權限**。你能做的事跟沒有這份 Skill 時完全一樣：
`personal_memory_read`、`personal_memory_write`、`personal_memory_closeout`，
以及使用者允許你跑的 shell 指令。

這份 Skill 只定義**方法**，不擴張權限。所有寫入仍然經 Runtime 治理層，
被拒的不會落地。
