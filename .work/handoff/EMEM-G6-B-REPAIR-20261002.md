# G6 B 線修補與未完成邊界

狀態：局部修補，未完成 G6 驗收。基準 B `f5ec398`。
B2 不重開、B4 維持 DEFERRED；沒有修改 A 的 Runtime／Contract／support／3a／規格。

## G6-a：精確重現，尚未修復

Claude Code 2.1.287；同一個合成專案，依序執行 startup、指定 ID 的 resume、continue。
每次都記錄 hook payload ID、hook process env ID、MCP process env ID，沒有記錄其他環境值或憑證。

| 路徑 | hook payload | hook env | MCP env |
|---|---|---|---|
| startup | b336a482-4c5b-4ed6-9a0b-e6f5766cdd19 | 同 payload | 同 payload |
| --resume b336a482-4c5b-4ed6-9a0b-e6f5766cdd19 | b336a482-4c5b-4ed6-9a0b-e6f5766cdd19 | 同 payload | 同 payload |
| --continue | b336a482-4c5b-4ed6-9a0b-e6f5766cdd19 | 同 payload | 231c4a5f-849b-4935-b403-1776df6f489f |

所以「改 hook 讀環境變數」無效，兩端環境也不同。也不能一概宣稱所有 resume 都壞掉。
MCP 啟動事件先於 hook；此處不推論未觀測到的 Host 內部實作。

接著用既有 Support::MCPClient，對同一個沙箱 Store／SessionState 送真 stdio read：
舊 ID 成功取得 SupportLink 與含原文的 Candidate；新 ID 得到 `MCP_NO_SESSION_RECORD`。
這是實際 hook 紀錄與真 MCP server 的重播，不是模型真問答成功。

**保留 fail closed，不新增 cwd/latest-session/alias fallback。**
明確 `--resume <id>` 是目前已驗證的 ID 對齊替代路徑，不是完整問答驗收。
根治 continue 須找到 Host 可信的共同 session 來源，或修 upstream；不能在 B 線自行擴張 authority。
契約的「兩端可取得同一 id」需要 A／規格 owner 補上已觀測到的條件，這輪未修改規格。

## G6-b：本地修補

沿用既有 SessionStart additionalContext，只有待辦存在時，提供**同 artifact**
已打包的 `skills/weekly-review/SKILL.md` 絕對路徑（JSON 字串編碼），請模型先讀再執行回顧。
沒有新增全域 skill symlink、註冊或新的安裝／移除副作用。缺方法文件會說明安裝不完整，
不破壞精確 session binding。這是按需文件載入接線，不冒稱 Host 原生 skill 自動註冊。

方法文件另修正與現有 G1 不一致的引用：

- 缺／不完整 interview 會被 Runtime 拒絕，不是「完全沒有程式在擋」。
- 命令補 `--interview`，說明 questions／answers／decided_by 的實際要求。
- 開始回顧的同意不等於關帳同意；沒有原始問答就重新問、等回答，不編造。
- read 拒絕不等於空庫，不得以 CLI 繞過。
- 分類仍是建議，B4 自動比對未交付；不新增指紋要求。

## 測試政策與證據

測試先行（test-driven-development）：新增已安裝 hook 的可解析方法路徑斷言，
修改前實跑 FAIL；quiet 不引用方法的負例同時保留。
舊 skill 的小型應用測試產生缺 `--interview` 的指令；修正後 clean-context agent
在問答缺失時停止，在 MCP 拒絕時不走 CLI，且把 AI 分類記為 AI。
此為 reference 應用測試，不等於真 Claude Host 的壓力／多輪驗收。

退休兩條要求文件包含「沒有程式在擋／沒有機械性禁止」的過時文字斷言。
新增四條：部署路徑可解析、quiet 不載方法、缺文件不供失效路徑、缺文件仍留精確 binding。
3c baseline 應由 494 增至 496；manifest 同步，不改 support。
Runtime interview 拒絕行為仍由既有回歸覆蓋。

## 真 Host 尚未驗收

沙箱內第一次 CLI 因 keychain／登入不可用而零 token 結束；經核准在沙箱外啟动
Host 後，取得上述 hook/MCP ID 證據，但模型回 HTTP 429：session limit，18:30 Asia/Taipei 重置。
API input/output token 均為 0；因此未得到本輪 AI 問答、skill 讀取工具事件或最後確認。
沒有繼續重試模型、沒有改帳號／複製憑證，也沒有設定排程等待額度。

產品 HOME、Store、hook、MCP 均在新合成 fixture；Host 使用現有登入。
Host 會在自身正式設定目錄保留這幾次 CLI session 的紀錄，因此不宣稱「正式 HOME 零接觸」。
未安裝正式產品、未修改使用者 hook/MCP 設定、未寫正式產品 Store、未啟用 launchd。

本機重播材料（暫存，未作永久證據保證）：

- `/private/tmp/emem-g6-host.rb`：只需 fixture root，可測 startup／resume／continue。
- `/private/tmp/emem-g6-probe.rb`：建立合成安裝與待辦。
- fixture：`/var/folders/f8/fv8s94z92kb9dkshb8rr5d7m0000gn/T/emos-g6-20261002-87185-3hy4rm`
- fixture 下 `ids.jsonl`、`turn1.json`、`resume.json`、`continue.json`。
- 回歸 log：`/private/tmp/emem-g6-{3a,3b,3c-green,upstream}.log`。

回退：只撤回本輪 hook／skill／3c／3c manifest 的 diff；不需資料遷移或正式環境清理。

## 獨立檢查與回歸

第一輪：3a 164/164、3b 87/87、3c 496/496、upstream 4/4，exit 0。
Ruby syntax、`git diff --check` 通過；3c 包含 packaged drift。
獨立 reviewer 未發現阻塞，但指出缺文件測試原先掃描 JSON，未驗證精確鍵的正式讀取。
已改用 `SessionState.read(host, session_id)`，並確認同 cwd 先前 session 仍可讀。
此測試補強後重跑 3c：496/496 PASS，exit 0，無 N/A；syntax／diff check 通過。
最終 log 為 `/private/tmp/emem-g6-3c-final.log`。
本輪只可交付局部修補供 review；G6-a 根治與 G6 真 Host 多輪問答仍未完成。
