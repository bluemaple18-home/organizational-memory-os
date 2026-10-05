# G6-a A 方案合入主線 — Mainline 交接

狀態：MERGE_VALIDATED；全部閘門通過，可 fast-forward main。本紀錄隨受驗內容一起進 main；ZIP 重打與 ZIP 真機驗收留給 CC。

## 授權與固定版本

- Owner 轉達 CC 對 `5879330` 的 GO 並明示「可以合入 main」。
- 本次開始時 main 已是 `b3136877d95dccbf2e70fa83c151362b14124522`，不是先前提醒的 `0968ea7`；差異是新增 CC 複核與真機證據，本輪全部保留。
- 在既有乾淨隔離 worktree 以 B 的 `5879330` 合入 main 的 `b313687`，merge commit=`8945d1a2fb67d6e01f73a82892260455760a9fe2`。
- 兩邊修改路徑無重疊，ort merge 無衝突、不需要手動解衝突。兩 parent 都是合併結果祖先。
- 逐檔核對：G6-a 的 5 個產品／測試檔與 `5879330` 位元組一致；contract.rb 與 visibility 卡與 `b313687` 一致，沒有把 A 的 dead code 移除改回去。

## 保護 main 使用者內容

- 合併前：17 項 dirty status，展開後 78 個既有修改／未追蹤檔案。
- 記錄每檔 SHA256、mode（symlink 記 target）、staged/unstaged diff 摘要與完整 porcelain status。
- 更新 main 前重查 HEAD、dirty snapshot 與受更新路徑的交集；只允許 fast-forward，不 stash/reset/clean。
- 更新後再次比對同一份 snapshot，結果另於本輪交付回覆列出。

## 合併版本實跑

| 檢查 | 結果 |
|---|---|
| 3a | 164/164 PASS |
| 3b | 87/87 PASS |
| 3c | 508/508 PASS |
| upstream | 4/4 PASS |
| runtime contract validator | PASS，surfaces=2 hosts=2 codes=51 |
| weekly review cycle validator | PASS，statuses=4 |
| packaged governance drift | PASS，9 files byte-identical |
| g6_review_entry | 6 runs / 78 assertions / 0 failures |
| g6_skill_registration | 32 runs / 125 assertions / 0 failures |
| git diff/show --check | PASS |

完整 conformance 各自使用合成 HOME；原始測試 log 在本機 `/private/tmp/emem-g6a-merge-QYwA8n/`。這不是 ZIP 安裝驗收，也不是新增真人操作證據。

## 交給 CC 的下一步

1. **從更新後 main 重打新 ZIP**，記錄來源 commit、artifact identity 與 ZIP SHA256；舊 `bcca5b07…` 不含 `5879330`，不要沿用。
2. 從新 ZIP 解出，在沙箱安裝，驗 `-c` → 拒絕且不越權 → 提供正確原 ID 指令 → 明確 `--resume <id>` → MCP 成功。
3. 記錄 ZIP 的安裝與真機證據後再裁交付，不以目前 source tree 測試取代 ZIP 驗收。

## 保留的界線

- **這是恢復指引，不是讓 `-c` 恢復可用。** 不宣告 G6／產品完整完成。
- 不推送、不正式安裝、不發送 ZIP、不代替 CC 做此次打包／ZIP 真機驗收。
- visibility 兩套詞彙 P1/P2/P3 與既有資料是否回溯仍待 Owner 裁決，inbox.rb 不動；本卡不阻塞本次已核可合併。
- B4、D1～D3 維持 DEFERRED；正式家目錄殘留空 DB 原樣保留。
- main 既有未提交內容屬於使用者，不是 Codex 的所有物；本輪只提交此交接紀錄，不吸收那些內容。
