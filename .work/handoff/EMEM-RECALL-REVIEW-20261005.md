# 複審交付包｜召回 ＋ effective-state 投影

```
base       7523c38
review     c3a5d81      ← **唯一一個 SHA**（上一輪 handoff 鎖錯，見 §1）
cards      .work/CARD-PERSONAL-RECALL-BOUNDED-20261005.md
           .work/CARD-PERSONAL-EFFECTIVE-STATE-PROJECTION-20261005.md
輪次        第 1 輪 NO_GO → repair。**見 §2 的 Hard Stop**
```

## 0. 結論

五條 P1、三條 P2 全部修掉，逐條用你的原始反例反驗過。沒有爭論任何一條。

**而且其中一條觸發了 Hard Stop，所以我改了修法的形狀，不是補第四個 if。**

## 1. 先修你指出的 scope 污染

```
你指出：8afb23c 同時提交整組 .work/JIRA-KNOWLEDGE-20261005，
        而 handoff 鎖 8afb23c、我口頭說的卻是 4c23f33。
```

**兩件都是我的錯。** 我又用了 `git add -A .work`，把 Owner 的 JIRA 卡片
誤 add 進來——**這是第二次**（第一次在 10/05 上午已經 reset 過一次）。

處理：`git reset --soft 7523c38` → 把 JIRA 路徑 unstage → JIRA 的 12 張卡與
執行 receipt **完整回到未提交** → 重做成**單一 commit** `c3a5d81`。
本 commit `git diff --cached --name-only | grep -ci jira` = **0**。

## 2. ⚠️ Hard Stop：同一個根因第三次

```
repair-01 P1-1   guard 有定義卻從未被呼叫，而測試只打 Contract.resource_problem
repair-01 P1-3   ReviewQueue 依賴被「測試先 require」遮住
本輪     P1-1   RecallTool 從來沒被呼叫過，只斷言它出現在 tools/list
```

**三次的修法都是同一形狀：「讓那一條測試改走正式入口」。**

依既有規則，第三次之後不該再補第四個同形狀的修法，而要一次定義完整。
所以我立了 `test/surface_coverage.rb`：

| | |
|---|---|
| MCP 工具 | 九支**全部**必須有測試真的發過 `tools/call`。沒有欠債空間 |
| CLI 子命令 | 既有欠債明列成 `CLI_COVERAGE_DEBT`，**只能縮不能長** |
| 欠債清單 | `write / journal / schedule / closeout / uninstall / rollback` —— 每一個我都實測確認無端到端測試，不是偵測誤判 |
| 反向保護 | 清單裡若出現已經有測試的項目也會轉紅，避免它變成「放寬條件的地方」 |
| 枚舉承重 | 另有一條斷言檢查枚舉本身（工具 ≥ 8、子命令 ≥ 10），否則前兩條會變成空檢查 |

**驗證它承重**：把 `run_cli("recall"` 改名 → 立刻轉紅說 `["recall"]` 未覆蓋。

偵測的實作細節：**來源先做空白正規化**才比對，因為真實呼叫常跨行
（`client.call_tool(\n  "personal_memory_accept",`）。第一版沒正規化，
漏掉兩支工具——漏掉在這支裡等於假綠燈。

配套 `test/mcp_tool_calls.rb` 提供那些呼叫：四支新 MCP 工具 ＋
`promote verify/ask/accept/decline`、`recall`、`inbox list` 的真實執行。

## 3. 五條 P1 逐條

| | 修法 | 反驗 |
|---|---|---|
| **P1-1** MCP 召回不可用 | 照其他工具既有寫法取身分（`MCPServer.identity` ＋ `refuse_no_identity`），scope 用 `binding["effective_scope"]`（實測值 `SELF_ONLY`） | `test_recall_tool_actually_returns_a_pack` 真的拿到 pack；把那行改回壞的讀法 → 轉紅 |
| **P1-2** 輸出沒用投影 | 投影結果真的進到輸出；`freshness` 改以最後一張查核憑證為依據並標 `freshness_basis` | 查核後 `effective_state=VERIFIED`、`verification_status=PASS`；三態各補一條測試 |
| **P1-3** scope 三欄沒承重 | 不支援的模式一律 fail closed（不是靜默回空）；`owned_by?` 連列上的 governance 一起比 | 三欄各自改成亂值 → `PMR_RECALL_REQUEST_INVALID`；governance 不符的列不進 coverage |
| **P1-4** 模型可解除上限 | `MAX_CONTEXT_BUDGET=20000`，**兩層都擋**（MCP schema 的 `maximum` ＋ Runtime 的 `request_problem`）；`relevance` 不再比 `memory_kind` | 一億 budget 被 schema 擋在送達 Runtime 之前；`intent="DECISION"` 現在選中 0 筆 |
| **P1-5** scope 污染 | 見 §1 | staged JIRA = 0 |

### P1-4 的兩層都要驗

你指出「需要產品控制的 ceiling」。我做了兩層，而且**兩層各有測試**——
只驗一層的話，拿掉另一層不會轉紅。schema 的 `maximum` 也會出現在
`tools/list` 裡，所以呼叫端看得到它存在（你明確要求的）。

## 4. 三條 P2

1. **零結果的 gap notice**：空 store 現在回
   「這個範圍內還沒有任何記憶可以召回」；有列但不相關時回
   「權限範圍內有 N 筆，但沒有一筆與這次的 intent 相關」。
2. **`closeouts.interview` 的宣稱撤掉**。Runtime 的召回只讀 `memory_rows`，
   `closeouts` 是另一張表。**撤掉宣稱而不是改寫驗收條文**——要召回每週回顧
   的原話，讀取路徑與 permission 決定都不同，另開卡。
3. **`validate_recall_context_pack_contract.rb` 納進 `conformance_upstream`**
   （4 → 5 檢查）。那支 validator 是既有的（`f3bb423` 的 refactor 產物），
   不是我寫的——我只是把它接上。

## 5. 收斂判定

```
輪次    第 1 輪 review → repair（本輪）
根因    五條分屬：假覆蓋（P1-1，**第三次**）、投影沒接到輸出、
        欄位未承重、無上限、git scope 污染（**第二次**）
判定    **收斂，但有兩個重複根因，所以兩者都改了形狀而不是只修實例**
        假覆蓋 → 立枚舉式結構斷言
        git scope → 本輪起不再用 `git add -A .work`，逐路徑 add
```

## 6. 回歸

```
3a 164/164   3b 87/87   3c 508/508   upstream 5/5
validate_personal_memory_runtime_contract   PASS
validate_packaged_governance_drift          PASS（9 files byte-identical）
validate_recall_context_pack_contract       PASS
g6 32+6   verification_seam 10   promotion_to_record 15
promotion_repair_01 12   recall_bounded 25   mcp_tool_calls 11
surface_coverage 3
```

六個變異各自轉紅、還原後全綠（entry_for 不用投影／owned_by? 不比 governance／
budget 無上限／relevance 又比 memory_kind／零結果不給 notice／MCP 回到壞的
binding 讀法）。

> 變異 6 第一次跑時沒轉紅，我查了原因：是 perl 的多行 regex 沒匹配到，
> **不是測試不承重**。手動套上同一個變異後確實轉紅。這件事我寫出來，
> 因為「變異沒轉紅」如果不追到底，就會變成假的承重證明。

## 7. 仍未處理

1. **分詞**：中文 substring 比對會誤命中，只做了長度過濾。換向量索引時
   `terms_of` ／ `relevance` 是唯一要改的地方。
2. **`relevance` 的排序權重是我選的**（相關度 → Record 優先 → 新的優先），
   沒有上游依據。
3. **`stale` 用 `review_due_at` 已過**。契約沒有 staleness 定義。
4. **`runtime.rb` 941 行**、evaluator 423 行，重構卡已開，本輪沒拆。
5. **召回沒有真人驗收**：要在真對話裡證明 AI 會自己帶出舊記錄，需要 G6 腳架。
6. **`closeouts.interview` 的召回**（§4.2）未開卡。

## 8. 請你回答

```
Q1  §2 的結構性斷言夠不夠？CLI 的欠債清單這個做法可接受嗎，
    還是你認為應該一次補齊六個？
Q2  P1-3 的「鎖死單一模式」是不是把問題推遲而非解決？
Q3  P1-4 的兩層防護有沒有第三條路可以繞過？
Q4  還有哪一支對外表面是「存在但從未被真的呼叫」？
```
