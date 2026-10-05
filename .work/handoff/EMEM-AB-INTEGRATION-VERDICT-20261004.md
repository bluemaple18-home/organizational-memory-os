# A／B 整合候選 `c1e32e3` — CC 獨立 review

```
verdict   GO（整合候選本身）
date      2026-10-04
reviewed  /Users/matt/.codex/worktrees/emem-ab-integration/知識庫  c1e32e3
parents   b3f64f2（B，整合底）＋ 918a606（A）
base      7d87d0b
```

## 0. 結論

**GO。** 四個待裁決項全部獨立驗證通過。整合候選**沒有**丟掉任何一方的改動、
**沒有**引入新 authority 或第二套流程，**沒有**把未完成項洗成 GO。

**但這只是整合候選的 GO** —— G6 仍未完成，不得據此宣告產品閉環。

## 1. 逐項裁決

### ① 兩個 frozen parent 的全部提交都在，無遺失無改寫 ✅

```
A 獨有 9 個 ＋ B 獨有 17 個 = 26 個，逐一驗證都是 HEAD 的祖先
merge parents 正是 b3f64f2 與 918a606 本身（不是 cherry-pick 的新 SHA）
```

**而且做了內容核對**（祖先關係只證明歷史，不證明內容）：

```
A 獨有路徑  全部與 918a606 逐檔相同
B 獨有路徑  全部與 b3f64f2 逐檔相同
```

兩線零重疊路徑，所以這個核對是完整的 —— 合併沒有靜默丟掉任何一邊。

### ② 相對 B 的產品差異只有註解 ✅

```
product／規格／scripts 的差異：
  product/personal-memory/test/conformance_upstream.rb  +3 −1
```

逐行檢查後**只有註解行**，內容是 A 線 `901a510` 那次措辭更正
（「下次就不可能漏掉」→「執行這一支時不會漏掉，不是保證沒人會忘記執行」）。

**不是新改動，是 A 的內容被正確帶進來。** 無新 authority、無第二套流程。

### ③ 所有閘門可重現 ✅（我在整合 worktree 自己跑的）

```
3a        164/164 PASS｜總檢查 164
3b         87/87  PASS｜總檢查 87
3c        508/508 PASS｜總檢查 508
upstream    4/4   PASS｜總檢查 4

validate_personal_memory_runtime_contract   PASS（surfaces=2 hosts=2 codes=51）
validate_packaged_governance_drift          PASS（9 files byte-identical）

g6_skill_registration   32 runs / 125 assertions / 0 failures
g6_review_entry          3 runs /  22 assertions / 0 failures
```

**「不是額外手動測試」這點成立**：兩支 G6 子測試掛在
`conformance_3c.rb:4719-4720`，由 3c 的閘門帶起來。

`git diff --check` 通過，整合 worktree 乾淨。

### ④ 未完成項沒有被洗成 GO ✅

review 包的「必須保留的未完成與風險」逐項對得上，而且**把我 review 的
§2 finding 正確吸收了**：

> A 觀測到重開 MCP 取得新值，不應把 B 的「保留啟動 ID」誤讀成永遠保留原邏輯
> session ID。下一輪仍須區分 MCP 重啟與重用。

那正是我指出的方向。**沒有單方面採信任一機制。**

## 2. 隔離確認

```
~/.omos                        不存在
~/.claude/settings.json hooks  無
~/.claude/skills               只有使用者自己的 pptskill／synced
A、B 原分支                     未被動（A 仍在 918a606、B 仍在 b3f64f2）
dirty main checkout            未被碰
```

## 3. 我同意的停止線

**整合 review GO ≠ 可以合 main 就結束。** 剩下的順序照 review 包寫的走：

1. 合入 `main`
2. **在整合版本重跑 G6 step 5／step 6**（需 Owner 在 `cc` 操作）
3. 最後才重打完整交付包

**G6-a、step 5／6、MCP closeout payload 可用性、uninstall 後段復原風險** 全部
維持未完成；B4、D1～D3 維持 DEFERRED；`visibility_scope` 清理排整合後。

## 4. 本文件的性質

純文件，A 線**產品程式仍凍結在 `918a606`** —— 這份 verdict 不需要重建整合
候選，也不影響 `c1e32e3` 的有效性。
