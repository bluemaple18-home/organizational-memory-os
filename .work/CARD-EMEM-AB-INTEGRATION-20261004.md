# A／B 隔離整合

狀態：READY_FOR_INDEPENDENT_REVIEW；只到可獨立審查的整合候選，不操作 main。

## Objective／scope

依 Owner 前述順序，以 B `b3f64f2` 為底合入 A `918a606`。
共同基準 `7d87d0b`；獨有 B 17、A 9 commits，異動路徑交集為空。
凍結兩線指標，不新增功能。Mainline review 尚未 GO，不併 main、不 push、不部署。
B4、D1～D3 仍 DEFERRED，visibility_scope 清理整合後另處理。

## Constraints／facts

- main 位於另一 checkout，`CLAUDE.md` 有未提交修改及多個 untracked 文件，全部保留。
- 整合在 app-managed 獨立 worktree；不拿 B worktree 直接做 merge。
- A 在基準後的產品目錄變更只有 conformance_upstream.rb 註解，其餘為交付文件／證據。
- CodeGraph 新工作樹未索引，改用 rg；不自行建索引。
- 新 checkout 不含 ignored vendor/bundle；從凍結 B 的同 lockfile 相依快取複製到
  新工作樹再離線驗證，不新增下載、不修改 A／B 的相依檔。
- 不重啟正式 Host、不改正式 HOME／Store／排程。
- 整合驗證 GO 與 G6 功能完成是兩件事；G6-a、step 5／6 的未完成不得因 merge 消失。

## Acceptance／steps

1. 確認 B baseline 可執行且保持 clean；建立 codex/ 整合分支。
2. merge A（無衝突才自動續行，有實質衝突先確認）。
3. 3a／3b／3c／upstream；3c 必含 G6 32＋3 tests；兩個 validator 與 drift 留獨立紀錄。
4. 核對 A、B 全部提交包含於整合候選，產品程式相對 B 無非預期差異。
5. 寫交付 receipt 與 review 範圍，等待整合結果的獨立 review；本輪不逕認 Mainline GO。
6. review GO 後才處理進 main；再於整合版本重跑 G6 step 5／6，最後重打交付包。

Rollback：本輪僅新增隔離分支與 merge commit；A、B、main refs 不動。
保留整合工作樹供審查；不以 reset／刪分支或清除使用者檔案回退。

## 自驗結果

無衝突合入；相對 B 的產品差異只有 upstream 測試註解，lib／skills／governance 無差異。
3a 164/164、3b 87/87、3c 508/508、upstream 4/4；runtime 與 weekly cycle
validator、9 檔 drift、syntax／diff check 全綠。3c 已實跑 G6 註冊 32 tests／125
assertions 與入口 3 tests／22 assertions。A、B refs 未動，main dirty 內容保留。
交付：`.work/handoff/EMEM-AB-INTEGRATION-REVIEW-20261004.md`。
等待 CC 獨立整合 verdict，未宣告整合 GO，未執行後續 G6 真 Host 重播或重打交付包。
