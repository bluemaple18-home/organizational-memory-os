# 每週回顧流程 repair-01 — 定點 re-review 交付包

> **後續措辭更正（Owner 2026-10-02）**：本文中任何讀起來像「每週回顧正常
> 觸發」的敘述，一律以 `EMEM-WEEKLY-REVIEW-FLOW-TRACE-20261002.md` 的更正為準
> ——已驗證的只有「SessionStart 已產生 additionalContext」，
> **AI 是否實際開口待 G6 驗證**。本文其餘內容維持 immutable。

```
base       a3dc071
review_01  d193912   （NO_GO，P1×3 ＋ P2×1，immutable）
repair_01  <本次>
```

定點 diff：`git diff d193912..HEAD`

## 1. P1-1 讀錯 receipt — 成立，產品 bug

`Presence.enabled?` 只讀 process `HOME`，所以 `doctor --home X` 與
`cli --home X` 都忽略 X 裡的設定 —— **使用者在目標 home 明確開啟也不生效**。

這與我上一輪才修的「`Doctor#presence_checks` 忽略自己的 `product_root`」
**是同一類錯誤**：用了全域路徑，而不是被告知的那個。我沒有一次看完所有
用全域路徑的地方。

**修法**：開關一律讀「被告知的那份 receipt」。

```
Runtime.open(path, receipt_path:)   新增；不給時才退回 process HOME
cli with_runtime(path, opts)        由 --home 推出 receipt
Doctor#presence_checks              用 @installer.receipt_path
MCPServer.build                     明確傳（與 load_identity! 同一份）
Installer 內部                      明確傳自己的 receipt_path
```

**實測**（`HOME=/tmp`，但 `--home` 指向有開關的沙箱）：

```
OK  presence_capability  已啟用；這台機器可以做生物辨識，關帳會跳一次確認
```

修正前這裡會是「未啟用」。

**新增 7 條檢查**，含一條結構性的：

```
產品碼不得呼叫無參數的 enabled?（那等於讀 process HOME）
```

反證：把 `presence.enabled?(presence_receipt_path)` 改回 `presence.enabled?`
→ **RED**。

## 2. P1-2 ＋ P1-3 我的事實陳述錯誤 — 成立，逐條更正

### 更正一：「全新安裝當天不會提示」

**那句話是錯的。** 你的反例成立：週五 10:00 安裝、17:00 開 Host，已跨過
16:00 anchor → 會產生 W40 outstanding，甚至顯示 `0 筆待處理`。

**正確的說法**：提示的條件是 `ReviewLedger.outstanding` 回非 nil，
也就是 **origin 之後存在已過 anchor 而未關帳的週期**。
我實測時剛好是「安裝當天且尚未跨過 anchor」，就把那個特例寫成了普遍規則。

### 更正二：「這才是 AI 開口的來源」／「讀到 → 載入 → 五步」

**宣稱過強。** 我只證明了：

```
✅ SessionStart hook 會產出 additionalContext（實測字串在 §2）
❌ Host 確實把它送進模型           ← 未證明
❌ AI 會因此載入 skill 並開口       ← 未證明
```

後兩段是**我的推論，不是觀測**。而且它與同一份交付包的 G1
（「沒有機械性保證問答真的發生」）**自相矛盾** —— 你抓得對。

**正確的說法**：hook 產出提示字串是**已驗證**的；
從那裡到「AI 真的開口」**沒有任何機械性保證，也沒有被觀測**。
那一段要由 Owner 真機確認（§5 的測試入口）。

## 3. P2 R5 斷言仍可繞過 — 成立

只抓 `==`／`!=`，所以 `eql?`、`equal?`、`casecmp`、`case/when` 都不轉紅。

**改用 Ripper**（同 Record 掃描器那一輪的教訓：不要維護簡化版 Ruby parser）：
走 AST 找 `:binary`／`:when`／`:case`／`:call`，比對運算子與方法名
（`== != === <=> eql? equal? casecmp casecmp? include? member? index`），
再看子樹有沒有 identity 欄位。

**反證（四種形式全紅）**：

| 形式 | 結果 |
|---|---|
| `== MCPServer.identity["tenant_id"]` | RED |
| `.eql?(...)` | RED |
| `.casecmp(...).zero?` | RED |
| `case … when MCPServer.identity["tenant_id"]` | RED |

**合法傳遞不被擋**：`owner_ref: identity["employee_owner_ref"]` → 綠。

## 4. 你已確認正常、本輪未改動的部分

- 預設關閉時 closeout 成功且 `user_presence_at=nil`
- 排程只執行通知命令，不能主動開啟 AI 對話

## 5. 回歸

```text
3a  119/119 PASS｜總檢查 119    （上一版 111/111，本輪 +8）
3b  46/46   PASS｜總檢查 46
3c  487/487 PASS｜總檢查 487
git diff --check 乾淨
真實家目錄無 ~/.omos；launchctl 無 omos job
```

> 本輪也修掉一個我自己造的回歸：`with_runtime(path, opts)` 我一律套用，
> 但 `cmd_inbox`／`cmd_init`／`cmd_status`／`cmd_read` 沒有 `opts` 參數。
> 3b 與 3c 當場抓到（各一條 FAIL），已改回那四支不帶 opts。

## 6. 仍未完成（不當成完成）

| | 缺口 |
|---|---|
| **G1** | 沒有機械性保證問答真的發生（卡 `CARD-CLOSEOUT-INTERVIEW-ACCOUNTABILITY-20261002` 已開，待裁決） |
| **G2** | 排程不能啟動對話 |
| **G3** | `0 筆待處理` 時也會提示 |
| **G4** | 真正的「續接」未實作 |
| **G5** | 沒有欠期時不提示，但沒有任何輸出說明原因 |
| **G6**（新） | **從「hook 產出提示」到「AI 真的開口」這一段沒有被觀測**，只能由 Owner 真機確認 |

## 7. 要求

定點重審 §1～§3。B2 請在這個新基準上再確認一次（你提到 3b 87/87、
3c 494/494 是加上 B2 之後的數字）。
