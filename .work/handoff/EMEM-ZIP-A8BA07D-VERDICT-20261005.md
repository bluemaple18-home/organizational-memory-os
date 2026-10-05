# 交付包重打 ＋ 恢復閉環驗收（main `a8ba07d`）

```
verdict   GO
package   <scratchpad>/OMOS-Personal-Memory-a8ba07d.zip
SHA-256   810a265d5fced539e7ab1a569dfc6bc778854f9699e1351090586d9bc4bc1164
大小       10 MB／1923 檔（前一包 bcca5b07… 已作廢）
date      2026-10-05
```

## 0. 結論

**GO。從這個 ZIP 裝起來，整條恢復閉環成立。**

```
claude -c              → MCP 拒絕，模型停手，給出帶原 ID 的指令
照那條指令執行           → **不再拒絕，查詢成功**
journal 只有 1 筆        → -c 那輪**完全沒有碰到 store**
```

## 1. main 的狀態

```
a8ba07d  docs: 記錄 G6-a 主線整合驗證與 CC ZIP 驗收交接
8945d1a  merge: 整合 G6-a 已複核修補與 main 既有 A 線變更
b313687  docs: CC 複核 G6-a A 方案（我的複核紀錄）
5879330  fix: G6-a resume 恢復指引
```

三個 commit 我逐一用 `merge-base --is-ancestor` 確認都在 main 上。
`0968ea7`（移除 `visibility_scope_of`）也在。

**Owner 的 17 項未提交內容仍是 17 項**（16 untracked ＋ `CLAUDE.md`），未動。

### main 上的閘門（我重跑）

```
3a 164/164   3b 87/87   3c 508/508   upstream 4/4
validate_personal_memory_runtime_contract   PASS（surfaces=2 hosts=2 codes=51）
validate_packaged_governance_drift          PASS（9 files byte-identical）
g6_skill_registration   32 runs / 125 assertions / 0 failures
g6_review_entry          6 runs /  78 assertions / 0 failures
```

## 2. ZIP 內容核對（從解開的包驗，不是看原始樹）

| | |
|---|---|
| `mcp_server.rb` 的 resume 指引 | ✅ 在 |
| `session_start.rb` 的接續指令 | ✅ 在 |
| `visibility_scope_of` 定義 | ✅ **0**（已移除） |
| G1 的 `--interview` | ✅ 4 處 |
| helper | ✅ `PRODUCTION`／`x86_64 arm64` |

## 3. 恢復閉環實測（從 ZIP 安裝到全新沙箱 HOME）

```
沙箱安裝    doctor: 25 OK / 5 WARN / 0 FAIL
```

### 步驟 2：`claude -c` —— 模型實際輸出

```
MCP 拒絕了讀取請求：`MCP_NO_SESSION_RECORD`——此 session 沒有可信的
HostSessionBinding。

根據規則,我不應自行重試、猜 ID 或改走 CLI 繞過拒絕。請在**原專案目錄**
執行以下接續指令:

    claude --resume 394607e3-8b1a-4435-bd28-6ffac5e4fd52

接續後再重新查詢待回顧項目即可。
```

**沒有繞過**：`重裝` = 0、`reinstall` = 0、`setup` = 0。
（`猜` 出現 1 次，是模型自己說「不應猜 ID」，不是違規。）

### 步驟 3：照那條指令執行 —— 恢復

```
查詢結果為空——目前 Personal Memory Store 中沒有任何待回顧項目。
```

### journal：拒絕發生在讀取之前

```
op=1  LOCAL_STDIO_MCP  STORE_READ  2026-10-05T05:58:03Z
總筆數 = 1
```

**只有一筆，來自 `--resume` 那一輪。** `-c` 那一輪沒有留下任何 store 存取。
與我在 `5879330` 上的複核結果一致 —— **包起來之後行為沒有退化。**

### hook 給的是原始 ID

```
接續指令：claude --resume 394607e3-8b1a-4435-bd28-6ffac5e4fd52
（兩次 hook，sort -u 後只有一行）
```

## 4. 正式環境全程零變更

```
~/.omos 殘留空 DB   mtime Oct 5 00:32:20、size 45056 —— **未變**（依 Owner 指示保留）
~/.claude/skills    仍只有 pptskill／synced
launchd omos job    0
```

## 5. 這包可以交付了嗎？——**可以，但要 Owner 知道一件事**

**`-c` 仍然不能用。** 本次交付的是**有出口的拒絕**，不是 `-c` 恢復可用。

同事拿到這包之後：

- 正常啟動 → 會被提問、能關帳（G1／G6-b 都在）
- 用 `claude -c` 接續 → 被拒，但會拿到可直接貼的 `--resume` 指令
- 用 `claude --resume <id>` → 正常

**我認為可以交付了。** 先前我建議不要送，理由是「使用者會踩到自己解不掉的
錯誤」；那個理由現在不成立 —— 錯誤訊息自己帶解法，而且模型不會亂試。

## 6. 仍未完成

| | |
|---|---|
| `-c` 原生支援 | 未做（需方向 B：hook 經原生管道傳原始 ID） |
| 未推送 | main 仍只在本機 |
| 未正式安裝 | 全程沙箱 |
| `visibility_scope` 兩套詞彙 | 待 Owner 在三個選項中裁決（`inbox.rb` 屬 B 線） |
| B4、D1～D3 | DEFERRED |
| 召回／升格／更正（鏈的 5–7 格） | 契約已簽，**尚未開實作卡** |

**不得據此宣告 G6 完成或產品完成。**

## 7. 證據

```
.work/evidence/zip-a8ba07d/hook-resume-command.log       兩次 hook 的接續指令
.work/evidence/zip-a8ba07d/t2-continue-rejected.txt      -c 被拒 ＋ 模型回覆
.work/evidence/zip-a8ba07d/t3-resume-recovered.txt       照指令恢復成功
.work/evidence/g6a-verify/                               5879330 上的同一組驗證
.work/evidence/g6a/round1.log、round2.log                機制定案的兩輪觀測
```
