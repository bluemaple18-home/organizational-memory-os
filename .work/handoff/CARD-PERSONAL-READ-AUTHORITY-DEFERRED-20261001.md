# CARD｜Personal 讀取 authority — DEFERRED

```
status    DEFERRED（有觸發條件，不是取消）
opened    2026-10-01
reason    目前沒有對應的產品 actor；威脅模型下屬條件性需求
```

## 為什麼不是「不做」

這些機制**在公司端部署時是真的需要**。現在不做的理由是**還沒有第二個
reader**，不是它們沒價值。寫成 DEFERRED 而不是刪掉，是為了讓被收掉的東西
**持續可見** —— 不能因為「不在範圍」就從回報裡消失。

## 延後的項目

| | 項目 | 為什麼現在不做 |
|---|---|---|
| D1 | `actor_action_policy` 15 格決策表（5 actor × 3 mode，含 `required_conditions`） | 產品只有一種 actor（EMPLOYEE）。沒有 manager／admin／reviewer／policy system |
| D2 | `CONDITIONAL` 未證明即 DENY 的條件證據來源（`source_acl_allows_requester`、`review_assignment`、`policy_bound_system`…） | 這些條件在本產品都還沒有證據來源 |
| D3 | scope narrowing 上限判定（`effective_scope` 是 ceiling，row 比上限寬即 DENY） | 目前只有一種 visibility mode 在用，讀取路徑也沒有實際發生 scope 收窄。**注意 D3 的觸發不綁第二種 reader**，見下方 |
| D4 | metadata-first Store seam（只取 metadata，授權後才以 authorized-ID 取內容） | 目前沒有第二個**合法** reader，也沒有跨程序／共享 Store 的 confidentiality boundary；tuple 不符的列以取出後 projection 處理。不應阻塞 B1 |
| D5 | Store access spy 常開 ＋「授權失敗時 content access count == 0」 | 同 D4 |

## D6｜receipt resolver 與 materializer（2026-10-01 追加）

**這是「尚未實作」的事實，不是「有保護但成功路徑未驗證」。**

| 事實 | 位置 |
|---|---|
| evaluator 對兩個 receipt **只做 `present?`**，不解析 | `personal_memory_resource_evaluator.rb:227／228／247／248` |
| **沒有任何東西簽發 receipt**（verification 或 acceptance） | `lib/`、`governance/scripts/lib/` 全域搜尋無結果 |
| 契約只要求 `*_receipt_ref` 存在，**沒有定義形狀或簽發方式** | `ai-work-record-boundary.yaml:84-85` |
| A6（PersonalAcceptance）BLOCKED 等 E 方案裁決 | 4b 卡 |

### 現在怎麼處理

Owner 裁決 2026-10-01（選項 A ＋形狀修正）：

- **不**建立永遠失敗的 receipt resolver
- **不**宣稱 A3 完成
- 只在 Record materialization 入口明確 fail closed：
  **所有** `PersonalMemoryRecord` 建立一律回
  `PMR_RECORD_MATERIALIZATION_UNAVAILABLE`
- Candidate 與 B 線不受影響

已移除的東西：原本的 `write_row_via` ＋ `MATERIALIZER_VIA` 是一個
**沒有 consumer 的 seam** —— 它讓 Record 寫得進去，而 receipt 只被
`present?` 檢查，等於任何呼叫端都能自己宣告「已驗證、已接受」。

為什麼可以直接關掉：**產品裡沒有任何地方建立 Record。**
`lib/`／`exe/`／`skills/` 全域搜尋只有註解與錯誤訊息提到它，唯一真的建立的
是測試。所以 fail closed 不會弄壞任何現有功能。

### 重新啟動的觸發條件

**兩個都成立**才一起開 A5＋A3＋A4：

- A6／E 方案**定案**
- receipt issuance 有**真實 consumer**

不得只因為「想讓 Record 能建立」就先做半套——那會重新打開偽造路徑。

## 重新啟動的觸發條件

**任一成立即重啟本卡**：

- 出現**第二種 reader**（manager／admin／reviewer／policy-bound system）
- Store 被**共享**（多人讀同一個 store）
- 出現**組織端讀取**路徑
- 需要 ACL／reviewer／policy-system 的**證據**

**D3 另有自己的觸發條件，不等第二種 reader**：

- 出現**第二種 visibility mode**（目前實際只用到一種），或
- 讀取路徑**實際使用 project scope narrowing**

同一個 owner 只要開始讀非 `EMPLOYEE_PRIVATE` 的資料，或 session 的
`effective_scope` 真的發生收窄，D3 就該重啟——那時「比上限寬即 DENY」
就有實際對象了。

> D4 的理由**不是**「沒有不可讀的列」。bounded 卡自己承認 store 可能被
> 汙染或誤併，所以 tuple 不符的列是**可能存在**的。兩張卡在這點上不得矛盾。

## 已知的事實，留給重啟時用

契約的決策表在 `ownership_visibility_contract.actor_action_policy`，
**不是** `visibility_scopes[*].default_readers`。

後者是**描述**「這個 scope 可以被哪些角色讀」；前者才是決策表，
每格帶 `decision` 與 `required_conditions`。A-seam v1 把前者當後者用，
導致較寬 scope 不必證明角色就能讀別人的列、收窄到 `SELF_ONLY` 仍讀得到
較寬 visibility 的列。**重啟時不要再犯這個。**

`source_acl_inheritance.rule`：
`"source ACL is a ceiling; personal memory may narrow but cannot widen
without promotion gate"`。
