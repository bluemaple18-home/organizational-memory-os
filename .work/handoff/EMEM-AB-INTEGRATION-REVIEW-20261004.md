# A／B 整合候選：交付獨立 review

狀態：READY_FOR_INDEPENDENT_REVIEW；整合自驗全綠，不等同獨立 review GO 或 G6 完成。

## 被審範圍

- 分支：`codex/emem-ab-integration-20261004`，app-managed 隔離工作樹。
- 第一 parent／整合底：B `b3f64f2eb7779b88189a9ca4a8699314561066cf`。
- 合入：A `918a606b2cb1e9a79491d9b92d6b7c7fbe8ffc79`。
- 共用基準：`7d87d0bd3479f0092b66052a3bf13a54758d16a8`；B 17／A 9 獨有 commits。
- 兩側變更路徑無交集，git merge 自動完成，無手動衝突解決。
- 相對 B，合入的 23 個路徑中，產品目錄只有 `test/conformance_upstream.rb`
  的註解更正。`lib/`、`skills/`、`governance/` 與 B 完全相同。
- 本輪只新增整合任務卡與本交付文件，沒有新增功能、修 G6 或清 visibility_scope。

## 隔離與相依

A／B 原分支與工作樹維持原 HEAD 且 clean。main 仍為 `e85b0fb`，其 dirty
`CLAUDE.md` 與未追蹤文件未動。未 push、未部署、未修改正式 HOME／Store／排程。

Git 不追蹤 `vendor/bundle` 與 `.bundle/config`；新工作樹先比對 Gemfile.lock
與凍結 B 相同，再複製既有 22MB vendor 快取；`bundle check` 通過。未下載新相依。
基準先跑 G6 入口 3 tests／22 assertions 與 upstream 4/4，均通過才做 merge。
整合 conformance 全部在新建的臨時 HOME 執行。

## 驗證紀錄

| 驗證 | 結果 |
|---|---|
| 3a | 164/164 PASS |
| 3b | 87/87 PASS |
| 3c（含 G6 兩個持久閘門） | 508/508 PASS；註冊 32 tests／125 assertions、入口 3 tests／22 assertions |
| upstream | 4/4 PASS |
| runtime contract validator | PASS，surfaces=2／hosts=2／codes=51 |
| weekly review cycle validator | PASS，statuses=4 |
| packaged governance drift | PASS，9 files byte-identical |
| A 的 Ruby 註解差異 syntax | PASS |
| git diff --cached --check | PASS |

從 `<integration-root>/product/personal-memory` 執行四支：

```sh
PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby test/conformance_3a.rb
PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby test/conformance_3b.rb
PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby test/conformance_3c.rb
PATH=/opt/homebrew/opt/ruby@3.4/bin:$PATH bundle exec ruby test/conformance_upstream.rb
```

建議 reviewer 外層 HOME 也指向 mktemp；測試自身仍會建立個別假 HOME。
兩支 validator 與 drift 從 repo root 跑，`BUNDLE_GEMFILE` 指向產品 Gemfile。

## 請 CC 獨立裁決的項目

1. 候選確實包含兩個 frozen parents 的全部提交，沒有遺失或改寫 A／B 成果。
2. 相對 B 的產品差異只有 upstream 註解，沒有新 authority 或第二套流程。
3. 四支 conformance、兩個 validator、drift 與 G6 子測試可重現。
4. 下列未完成項未被文件狀態洗成 GO；請回整合 verdict，不重審已過的 B2 實作。

這是 review 交付包，不表示已向其他對話傳訊或 CC 已收到／核可。

## 必須保留的未完成與風險

- G6-a：hook 和 MCP 取得不同的 session ID；A 觀測到重開 MCP 取得新值，
  不應把 B 的「保留啟動 ID」誤讀成永遠保留原邏輯 session ID。
  下一輪仍須區分 MCP 重啟與重用，不能假設任一方向自動產生可信映射。
- G6 step 5／6：最終確認後的保存、讀回未通過；腳架白名單應先對齊
  hook 的釘住版本絕對路徑／realpath。整合沒有修腳架，也沒有宣告產品閉環完成。
- MCP closeout payload 可用性與既有 uninstall 後段失敗復原風險均沿用原交付聲明。
- B4、D1～D3 DEFERRED；visibility_scope 清理排整合後。

## 下一步與停止線

獨立整合 review GO 後，才處理合入 main；G6 step 5／6 在整合版本重跑，
最後再重打完整交付包。本候選不替上述步驟做完，也不自行宣告其通過。
