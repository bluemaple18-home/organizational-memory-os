# G6：原生方法註冊與 CLI 入口切片

## 結論與原始問題

Owner 要的是正常「主動詢問 → 讀內容 → 問答 → 確認 → 保存」，不是指紋。
本輪交付 **G6-b 註冊與入口修補**；**G6-a 未根治，完整 G6 不可關帳**。
開工 HEAD：`02cfdc8`；A 交接基準 `467b8aa`，無須等待 A。
B4 持續 DEFERRED，B1／B2／B3／B5 不重開。不 merge／push／正式安裝。

## 已改與未改

- Installer 在 Claude Code 被選入時，建立 `.claude/skills/omos-weekly-review`
  → `.omos/personal-memory/current/skills/weekly-review` 的原生 symlink。
- 同名 foreign file／directory／symlink（含懸空連結）及不安全父路徑先拒絕，
  不覆寫；缺來源方法也在任何安裝副作用之前拒絕。
- 沿用 current 指標切版本，不加第二份 skill、registry 或 writer。
- 安裝失敗撤回本輪新增連結與空目錄，既有 owned 連結保留；卸載只認精確 owned target。
- 實測發現 Skill 裸呼叫 CLI，但 Installer 沒把 CLI 放入 PATH。既有 SessionStart
  現在附同 artifact CLI 的 JSON 絕對路徑；Skill 的 due／history／done 改用該入口。
- Reviewer P2 指出只包雙引號仍會破壞含引號路徑；已改成 argv 或 POSIX 安全 shell
  單詞 recipe，補含單／雙引號的實際 shell CLI 回歸。
- 未改 Runtime、Contract、support、3a、MCP identity／binding 或 authority。
  不以 cwd／latest session／模型填 ID 修補 G6-a。

## 原生 Host 證據與驗收邊界

`.work/evidence/g6-registration-20261003/` 保存去路徑化觀測，不含模型思考或憑證。
Claude Code 2.1.288、模型由 Host 預設選擇為 `claude-sonnet-5`，使用合成資料。
Host parent 仍用既有 HOME 登入，可能寫入自己的 session history；產品 HOME／Store
全在沙箱，沒有改正式產品設定、Store、排程，也沒有複製登入資料。

`native-discovery.json`：透過 `--add-dir <fixture>/home`，Host 原生掃描該目錄
`.claude/skills`，`skills` 與 `slash_commands` 都出現 `omos-weekly-review`。
這證明原生發現成立；不冒充已在正式 HOME 安裝或 Codex 有相同註冊。

最後一輪 session `0d066627-a0a2-4025-a79a-712748282b05`：

| 回合 | 觀測 | closeouts |
|---|---|---:|
| 招呼 | AI 主動邀請回顧 | 0 |
| 同意開始 | 讀方法、MCP 讀原文，問保留／公司跟進 | 0 |
| 回答且說先不要關帳 | 整理內容並等待 | 0 |
| 明確確認 | 產生私人 interview，嘗試同版本 CLI；腳架拒絕執行 | 0 |
| 請讀回 | AI 如實承認未保存；SQLite 獨立觀測也為 0 | 0 |

使用者回覆均為腳本送入的**合成測試訊息**，不是 Owner 的真人在場證明。
MCP closeout 有開放但無成功提交；不能把確認前 0 筆當成完整 authority 證明。

## 未完成與停損

1. **G6-a**：`--continue` 仍可能讓 MCP 保留啟動 ID；hook／Bash 使用恢復 ID。
   既有精確 binding 查找仍 fail closed。官方 [env-vars](https://code.claude.com/docs/en/env-vars)
   與前輪原生探測一致；explicit resume／同 process 成功不代表 continue 已修。
   本輪 MCP request metadata 鍵名觀測未見另一個 session ID 來源，不能自行推導授權。
2. **最終保存與讀回尚未過**：本輪三個腳架／接線迭代分別遇到無效的 Write 路徑規則、
   Skill 裸 CLI 名稱，以及最後的 `current` 白名單不匹配 artifact `versions/<id>` 路徑。
   最後已看到模型依新方法使用正確版本路徑，但腳架只允許 current 字串。
   依同類失敗停止規則，沒有繼續第四次付費 Host 重播。
3. **MCP 工具可用性限制**：模型在 CLI 被擋後改送 MCP closeout，因工具只描述一般
   object，猜的欄位被既有契約拒絕。本輪未擴張 closeout schema 或建立第二條流程。
4. **既有 uninstall 原子性風險**：若 remove_activation 已刪 current／versions 才失敗，
   既有救援不能還原 artifact；恢復的 alias 也會懸空。兩名 installer Reviewer
   對照原始 HEAD 重現為既有問題，本輪未擴大為全安裝器交易重寫。不得宣稱所有卸載失敗皆完整復原。

下一步是修正**腳架的 exact executable preflight**：先用 hook 給的路徑與
`File.realpath` 確認允許字串，驗工具可執行再付費跑全序列；不得用廣泛 Bash allow
或 bypassPermissions。完成保存後須讀 weekly review history／SQLite closeout，
不能用 Candidate 的 PROPOSED 狀態代替週期帳查核。這不是在等 A，也不要求 Owner
決定 session 映射或接受 workaround。

## 測試與獨立 review

- 3a：164/164；3b：87/87；upstream：4/4，含 9 檔 packaged drift。
- 3c：508/508，明細見 `verification.txt`；新增兩個 subprocess gate，必跑下面兩支回歸，
  manifest 已同步。曾以 507/508 實際擋住尚未補 shell recipe 的版本。
- 註冊：32 tests／125 assertions；入口：3 tests／22 assertions，零 failure／error／skip。
- TDD：註冊原始 17 failures；缺來源另 2；缺 HOME／external store 另 1。
  入口原始 2 failures；review quoting 負例 1 failure；均修正後重跑。
- Installer Worker：`01a1026e-cffa-7c53-b269-7e713ac509f9`；其兩名獨立盲 Reviewer
  `01a10272-bd19-7443-91ef-04a241444509`、`01a10272-bdd7-7a93-8073-20e11991e670`
  回報該 alias 切片 PASS（不含上述既有 teardown 整體修復）。主線重跑完整 32 tests。
- 方法接線 Reviewer：`01a1027b-22dc-72c3-bf1d-c094a5cbaf93`；引號 P2 已修。
  最終複核：Spec／Standards 均通過本次切片，獨立 3 tests／22 assertions 全綠；不延伸至 G6。
- Ruby syntax、`git diff --check` 通過。Installer 副作用以兩名盲審及主線實跑確認；
  方法文件依 writing-skills 的實際失敗案例修正，並新增可重播閘門。

未安裝到正式環境；沒有刪除正式記憶，也未清理既有 schedule.log。
