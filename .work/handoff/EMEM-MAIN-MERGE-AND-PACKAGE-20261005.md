# 合入 main ＋ 重打交付包（Owner 指示 2026-10-05）

```
status   完成（未推送、未安裝到正式環境、殘留空 DB 保留）
main     e85b0fb → c1e32e3（fast-forward）
package  <scratchpad>/OMOS-Personal-Memory-main.zip
         SHA-256 bcca5b07473df98c6f7f3cff5d07ede904edd2ab64cfc7d62eba4be49fd32079
```

## 1. 合入 main

```
合併前    main e85b0fb，工作區有 17 項未提交（16 untracked ＋ CLAUDE.md modified）
可行性    main 是 c1e32e3 的祖先 → fast-forward
重疊檢查  未提交路徑 ∩ 候選變動路徑 = **空集合**（我獨立比過）
方式      git fetch <整合 worktree> HEAD && git merge --ff-only FETCH_HEAD
```

**合併後 main 在 `c1e32e3`，而那 17 項未提交內容逐項不變**
（16 untracked ＋ `CLAUDE.md` modified，數量與狀態都相同）。
**沒有碰使用者任何未提交的東西。**

### main 上的閘門（全部重跑）

```
3a 164/164   3b 87/87   3c 508/508   upstream 4/4
validate_personal_memory_runtime_contract   PASS（surfaces=2 hosts=2 codes=51）
validate_packaged_governance_drift          PASS（9 files byte-identical）
g6_skill_registration   32 runs / 125 assertions / 0 failures
g6_review_entry          3 runs /  22 assertions / 0 failures
helper                  PRODUCTION／x86_64+arm64，sha 與鎖定檔相符
```

## 2. 交付包

```
路徑      <scratchpad>/OMOS-Personal-Memory-main.zip
SHA-256   bcca5b07473df98c6f7f3cff5d07ede904edd2ab64cfc7d62eba4be49fd32079
大小      10 MB／1923 檔
```

**內容核對（從 ZIP 解出來驗，不是看原始樹）：**

| | |
|---|---|
| helper | `PRODUCTION`／`x86_64 arm64` |
| **G1** | `cli.rb` 有 `--interview FILE`（4 處引用） |
| **G6-b** | `installer.rb` 有原生 skill 註冊（5 處） |
| skill | `skills/weekly-review/SKILL.md` 在包裡 |

**沙箱完整安裝實測**（`--no-schedule`）：

```
doctor: 25 OK / 5 WARN / 0 FAIL
原生 skill symlink  .claude/skills/omos-weekly-review → current/skills/weekly-review
                    SKILL.md 透過連結讀得到
presence_capability 關帳在場確認未啟用（預設），關帳不需要指紋
```

> 5 個 WARN 是既有的 Host trigger／trust／Codex shadow／context 注入可觀測性，
> 與這次變更無關。

## 3. 遵守的邊界

```
不推送          git push 未執行（main 仍只在本機）
不安裝正式環境   所有安裝都在沙箱 HOME
殘留空 DB 保留   ~/.omos/personal-memory/personal.db
                mtime Oct 5 00:32:20、size 45056 —— **未動**
正式 Host 設定   ~/.claude/skills 仍只有 pptskill／synced
正式排程         launchctl 的 omos job = 0
```

## 4. 仍未完成（不得因為合了 main 就視為完成）

| | |
|---|---|
| **G6-a** | continue／resume 時 hook 與 MCP 的 session id 分歧。未解 |
| **G6 完整驗收** | 本次真人驗收只覆蓋單一 startup session 的 step 5／6 |
| B4、D1～D3 | DEFERRED |
| `visibility_scope` 清理 | OPEN（非阻塞），排整合後 |
| 交付給同事 | **尚未交付。** 要送之前請先決定是否接受 G6-a 未解 |

## 5. 要 Owner 決定的一件事

**這包要不要送 Lettie／Wen？**

送的話他們會拿到 G1（關帳要對答）與 G6-b（skill 真的被 Host 看到），
但 **G6-a 未解** —— 他們一旦用 `claude -c`／`--resume` 接續 session，
就會看到 `MCP_NO_SESSION_RECORD`，讀不到自己的記憶。

**我的建議：先不要送**，等 G6-a 修好。否則他們第一次接續 session 就會踩到，
而那個錯誤訊息對使用者是無法自己解決的。
