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
| D3 | scope narrowing 上限判定（`effective_scope` 是 ceiling，row 比上限寬即 DENY） | 單一 owner 下沒有需要收窄的對象 |
| D4 | metadata-first Store seam（只取 metadata，授權後才以 authorized-ID 取內容） | 單一 owner 下**沒有不可讀的列**，所以危害是條件性的；不應阻塞 B1 |
| D5 | Store access spy 常開 ＋「授權失敗時 content access count == 0」 | 同 D4 |

## 重新啟動的觸發條件

**任一成立即重啟本卡**：

- 出現**第二種 reader**（manager／admin／reviewer／policy-bound system）
- Store 被**共享**（多人讀同一個 store）
- 出現**組織端讀取**路徑
- 需要 ACL／reviewer／policy-system 的**證據**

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
