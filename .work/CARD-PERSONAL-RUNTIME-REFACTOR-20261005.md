---
id: PERSONAL-RUNTIME-REFACTOR-20261005
status: OPEN
type: refactor
lane: single（CC 做全部，GPT review）
traces: 升格卡 review（reviewer 2026-10-05：屬重構債，需另卡與變異重證）
---

# `runtime.rb` 919 行，拆它

## 事實

```
runtime.rb                           919 行（400 門檻）
personal_memory_resource_evaluator.rb 423 行（同一門檻，而且是 drift-gated）
```

`.agentskills/docs/coding-standards.md` 的硬上限經本 repo 的 CLAUDE.md 採用：
複雜檔 < 400。超過就是 Refactor-Mode 觸發，不是「繼續長」。

## 為什麼要另卡（reviewer 同意）

拆 drift-gated 的檔案不是搬程式碼：

- `personal_memory_resource_evaluator.rb` 在兩個位置必須逐位元組相同，
  拆檔要同步改 `GOVERNANCE_FILES` 與 `Installer::GOVERNANCE_FILES`
- 既有教訓（F-01，2026-09-09）：拆 validator 時「比對 stdout＋exit 相同」
  **不足以證明行為不變**——happy path 的 PASS 字串不會變，但原入口檢查的
  範圍會悄悄縮小。必須保留原檔名當 fail-closed aggregator，並**透過原入口**
  重跑變異
- `runtime.rb` 的 public 方法有結構性斷言（每個收 `kind:` 的都要拒 Record），
  移進 module 會讓 `public_instance_methods(false)` 看不到它們，等於默默削弱

## Scope

```
S1  先列「哪些 seam 是真的」：查核／確認／升格／關帳／讀取／寫入
S2  只拆已有清楚授權邊界的那幾塊，不依行數切
S3  原入口保留為 aggregator，fail closed
S4  每個搬出去的切片都要有一個單點變異，透過**原入口**證明 RED→GREEN
S5  結構性斷言跟著調整，且不得因為方法搬家而失效
```

## 不做

- 不依檔案大小切（見 `organizational-memory-os-slice-decomposition-rule`）
- 不在重構中改任何行為
- 不順手「優化」判定順序——判定在交易之外、之前是 Owner 的核心約束
