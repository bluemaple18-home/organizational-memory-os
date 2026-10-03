# B 線 `b3f64f2`（G6-b 註冊與 CLI 入口）— A 線獨立 review

```
verdict  GO（有一個實質 finding，不阻塞本輪交付）
date     2026-10-04
reviewed /Users/matt/Documents/ChatGPT/知識庫-emem-b  b3f64f2
baseline A 線 467b8aa
```

## 0. 結論

**GO。** 交付包宣稱的每一條我都獨立重現了。
有**一個實質 finding**：交付包對 G6-a 機制的描述與 A 線記錄的證據不一致 ——
那會影響 G6-a 的修法方向，但不影響本輪（G6-b）的正確性。

## 1. 逐條驗證（全部實測，獨立沙箱）

| 宣稱 | 結果 |
|---|---|
| Installer 建 `.claude/skills/omos-weekly-review` → `current/skills/weekly-review` 原生 symlink | ✅ 連結存在，`SKILL.md` 透過連結讀得到 |
| 同名 foreign file 先拒絕、不覆寫 | ✅ `INSTALL_NATIVE_SKILL_CONFLICT`，原檔內容完整保留 |
| 安裝失敗撤回本輪新增 | ✅ 失敗後**沒有留下 `.omos`**，撤回乾淨 |
| SessionStart 附同 artifact 的 CLI 絕對路徑 | ✅ 用**安裝後的** hook 實測，兩條路徑都指向 `versions/<id>/…`（＝正在跑的那個 artifact） |
| 回歸 3a 164／3b 87／3c 508／upstream 4 | ✅ 四支逐一重跑，數字完全相符 |

### 1.1 一個值得肯定的設計決定

hook 吐的是 **`versions/<id>` 的釘住路徑**，不是 `current` 的浮動路徑。
那表示模型用的 CLI 與產生提示的 artifact **是同一份**，升級中途不會錯版。

這也正好解釋交付包 §49-2 的腳架 blocker：腳架的白名單寫的是 `current` 字串，
而模型拿到的是 `versions/<id>` —— **腳架該改，不是產品該改。**

## 2. 實質 finding：G6-a 的機制描述與 A 線證據不一致

交付包 §49-1 寫：

> `--continue` 仍可能讓 **MCP 保留啟動 ID**；hook／Bash 使用恢復 ID。

A 線 `.work/evidence/g6/` 記錄的同一次 run（`claude -c`）：

```
startup  hook 8a759d14…   MCP 8a759d14…   相同 → 讀取成功
resume   hook 8a759d14…   MCP a1e4fb10…   不同 → MCP_NO_SESSION_RECORD
```

```
resume 的 MCP id == 啟動 id ?   False
resume 的 MCP id 是全新第三值 ?  True
```

**在我的 run 裡，MCP 不是「保留啟動 ID」，而是拿到一個全新的第三個值。**
hook 那端才是保持原值的（兩次都 `8a759d14…`）。

### 2.1 為什麼這件事重要

兩種描述會導向不同的修法：

| 若 MCP **保留啟動 id** | 若 MCP **每個行程換新 id** |
|---|---|
| 綁定紀錄可以用「啟動 id」當鍵，續接時仍查得到 | 「MCP 看到的 id」在任何方向都不可靠，不能當鍵 |

**兩者都可能發生**，取決於 continue 時 MCP server 行程有沒有被重啟
（我的 run 裡 wrapper 被叫了兩次，所以是新行程、新 id）。

**所以我的建議**：不要假設任一方向。先**把兩種情形都觀測一次**
（MCP 行程重啟 vs 重用），再決定鍵怎麼取。
`.work/evidence/g6/REPRO.md` 的腳架可直接重現 —— 兩個 wrapper 都記 UTC ＋
外部產生的 `RUN_ID`，從 log 的呼叫次數就看得出行程有沒有被重啟。

> **這不是要求 B 線改本輪交付。** G6-a 本輪明確未根治，這條是給下一輪的輸入。

## 3. 我同意的停損與未完成

- **G6-a 未根治**：交付包說得很清楚，沒有用 cwd／latest session／模型填 ID 去
  硬湊。**同意這個停損** —— 那三種都是「讓模型自報身分」的變形。
- **最終保存與讀回未過**：卡在腳架，**不是卡在 A 線**。§1.1 指出白名單該改成
  釘住路徑的 realpath，那就是交付包自己寫的下一步。
- **MCP closeout schema 未擴張**：模型猜欄位被契約擋下。**同意不擴張** ——
  擴張 schema 等於讓模型填更多欄位。
- **uninstall 原子性**：既有問題，兩名 reviewer 對照原始 HEAD 重現過。
  同意不在本輪擴大為全安裝器交易重寫，而且交付包明寫「不得宣稱所有卸載失敗
  皆完整復原」—— 那個措辭是對的。

## 4. 本輪沒有越界

B 線動的檔案（installer／skill／session_start／CLI 入口）都在 B 的所有權內，
或是 M1 已裁決歸 B 的 `entry/session_start.rb`。
**未碰** Runtime、Contract、`support.rb`、3a、MCP identity／binding。

A 線這邊無未決項，`467b8aa` 之後沒有新的產品程式變更。

## 5. 要求

本輪 **GO**，可直接進下一輪（腳架 preflight → 完整序列）。

§2 的機制差異請在下一輪開工前先釘清楚，否則 G6-a 的鍵會選錯一半。
