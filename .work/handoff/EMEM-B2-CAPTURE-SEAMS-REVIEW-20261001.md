# B2 前置接點（capture 前授權 ＋ 共用 capture source）— 定點 review 交付包

## 鎖定

```
base       fc16829   E 卡
review     <本次>
worktree   /Users/matt/Documents/ChatGPT/知識庫-emem-a
```

定點 diff：`git diff fc16829..HEAD`

> **給 B 線**：本輪動了 `inbox.rb` 與 `evidence_snapshot.rb`（切分文件 §4.6
> 授權 A 抽共用入口）。**請先 rebase 再接 B2。**

## 0. 這是我漏的，不是需求不清

B 線回報兩個接點不存在，**他說得對，而且不該在 B 線自己造授權**
（那會是第二份 authority）。

漏的原因：我的 A 線清單是從契約缺口來的（A1～A6 ＋ A-seam），
而這兩個接點是**切分文件指派給 A 的**，從來沒進過那張清單：

```
§4.6「（或 A 同意後抽出的共用入口）」                        ← 共用 capture source
研究報告「B2 可接既有 import，但必須先補 capture 前授權」      ← 前置授權
```

B1 解鎖只解了讀取那一段，寫入依賴我一直沒碰。

## 1. 接點一：`Runtime#authorize_capture!(surface:, binding:)`

### 為什麼需要

`Inbox.import` 原本的順序：

```
驗身分 → EvidenceSnapshot.capture（內容落磁碟）→ write_row（第一次 authorize!）
```

**授權發生在內容已經被快照之後。** CLI 走這條沒事（`LOCAL_CLI` 本來就不需要
binding），但 MCP capture 會變成「**先存下來再問准不准**」。

### 形狀

`authorize!` 是 private，這支是它唯一的公開別名，**不加任何新判定**。
`import_source` 的第一行就呼叫它。

## 2. 接點二：`CaptureSource`（檔案與文字共用）

`EvidenceSnapshot.capture` 原本從 `source_path` 推導三件事：副檔名是否受支援、
`source_anchor_profile`、`original_filename`。文字來源沒有路徑可推。

```ruby
CaptureSource::Build.from_path(path)
CaptureSource::Build.from_text(text, profile:, provenance:)
```

| 設計決定 | 理由 |
|---|---|
| `profile` **必須明確給**，不猜 | 猜錯會讓 Markdown 被當純文字存，而 profile 寫進 envelope 是來源識別，事後分不出來 |
| `provenance` 必須有 `executor_ref` ＋ `executor_session_ref` | 缺一即拒絕。**由 server 從 binding 取得，不得是模型可填的 tool 參數** |
| profile 對應表抽成**單一來源** | 原本寫在 `capture` 裡，兩條路共用同一張表 |
| `capture_surface` **不再寫死** `LOCAL_CLI_IMPORT` | MCP capture 進來之後那是錯的來源識別，改由呼叫端傳真實 surface |

### 2.1 跨來源種類的衝突規則（新定義，請重點看）

digest 目錄是內容定址，所以「相同內容再來一次」要決定採用或衝突：

- **檔案的規則與修正前完全相同**：`original_path` 必須相符
- **同為 `MCP_TEXT`**：採用既有快照（同一則筆記 capture 兩次是正常的）
- **跨種類**：先用檔案匯入、再用 MCP 送相同內容 → **衝突**，
  `INBOX_EVIDENCE_SOURCE_CONFLICT`。來源識別不同，不該靜默混用

> **請判斷這條規則對不對。** 另一種選擇是跨種類也採用，但那會讓 envelope 的
> `origin` 與實際來源不符。我選了報衝突。

## 3. B2 要怎麼接

```ruby
OMOS::Inbox.import_source(
  runtime, store_path,
  OMOS::CaptureSource::Build.from_text(
    text, profile: "MARKDOWN_TEXT_V1" 或 "PLAIN_TEXT_V1",
    provenance: { "executor_ref" => <從 binding>, "executor_session_ref" => <從 binding> }
  ),
  memory_kind: kind, owner_ref: <從 receipt>, tenant_id: <從 receipt>,
  surface: MCPServer::SURFACE, binding: MCPServer.binding
)
```

**不得**自己呼叫 `EvidenceSnapshot.capture` 或自己組 Candidate（§4.6）。
`profile` 與 `memory_kind` 可以是 tool 參數；**`provenance`、`owner_ref`、
`tenant_id` 不得是**。

## 4. 反證（六個全紅）

| | 變異 | 結果 |
|---|---|---|
| **Q1** | **授權移到 capture 之後（＝修正前的順序）** | **RED**｜`被拒時磁碟上沒有留下 evidence snapshot` |
| Q2 | `authorize_capture!` 變成空殼 | RED |
| Q3 | provenance 缺漏放行 | RED |
| Q4 | profile 不驗、猜一個 | RED |
| Q5 | 跨來源種類靜默混用 | RED |
| Q6 | envelope 不記 MCP provenance | RED |

**Q1 是這個接點存在的理由**：觀測點是**磁碟上有沒有留下 snapshot**，
不是看原始碼長相。授權在 capture 之後的話，被拒的請求已經把內容寫到磁碟了。

對照組：合法 CLI import 仍然成功並產生一份 snapshot ——
證明上面幾條不是因為整條路壞掉才過。

## 5. 回歸

```text
3a  71/71 PASS｜總檢查 71          （上一版 59/59，本輪 +12）
3b  46/46 PASS｜總檢查 46
3c  485/485 PASS｜總檢查 485        （有 codex）
3c  482/482 PASS｜總檢查 485，N/A×3 （無 codex）
git diff --check 乾淨
真實家目錄：無 ~/.omos
```

跑變異時我的還原腳本漏還原 `evidence_snapshot.rb`，殘留的變異讓 3a 掉到
70/71 —— **conformance 當場抓到**，這就是它該做的事。已還原。

## 6. 要求

就 §1～§4 給 GO 或 NO_GO，重點在 **§2.1 的跨來源種類衝突規則**，
以及 §3 的接法 B 線是否接得上（這次請直接說接不上在哪，不要客氣）。

本輪**沒有**碰 `contract.rb`、`規格/`、`mcp_server.rb`、或 B 線的檔案。
