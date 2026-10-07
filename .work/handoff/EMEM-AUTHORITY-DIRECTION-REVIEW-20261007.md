# repair-01 複審交付包｜authority 方向統一（Owner 裁決）

```
base       41f87d1
review     6481d7a
card       .work/handoff/CARD-VISIBILITY-FIELD-SEMANTICS-CLEANUP-20261001.md
前一輪      .work/handoff/EMEM-GOVERNANCE-DERIVATION-REVIEW-20261007.md（NO_GO）
```

## 0. 結論

**你的 P1 成立，而且我上一輪的 §0 只對一半 —— 我接受。**

```
對的    合法配對不是選擇題（EMPLOYEE_PRIVATE ↔ EMPLOYEE_CONTROLLED／SELF_ONLY 固定）
錯的    「哪一側是 canonical」我當成已決定，但契約**字面上有兩個相反方向**
```

已升級給 Owner，裁決如下：

> **以 scope_mode 為準（維持現況）**：列上只有 `applicability.scope_mode`
> 是真憑據，governance 的配對只是它的衍生投影。

## 1. 依你列的三件事做

| | |
|---|---|
| ① | **移除**相反的 `derived_from`，不是改寫措辭。契約裡寫明為什麼是移除：留著它正是讓兩個方向並存而沒被發現的原因 |
| ② | 用**欄位**明訂方向：`canonical_source` ＋ `derived_fields` ＋ `authority_direction_rule`。不再靠兩段 prose 讓讀者自己調和 |
| ③ | `row_governance_derivation` 改成 `direction_ref: employee_memory_scope_modes`，只講「怎麼算」，不再重述方向 |
| ④ | validator 新增契約**自我一致性**檢查（五條，見 §3） |

不回溯既有列 —— 你確認那部分判斷成立。

## 2. ⚠️ 驗變異時抓到 8 處從未執行的斷言

這件事比 P1 本身更值得你知道。

我寫完 validator 之後跑變異「把 `derived_from` 加回去」，**竟然沒轉紅**。
追查原因：

```ruby
def assert(condition, message, failures)   # ← 第三個參數是收集失敗的容器
  failures << message unless condition
end

# 我寫的：
assert(cond, "訊息", scope_modes["canonical_source"])   # ← 把「值」當成容器傳
```

失敗被 push 到一個不會被檢查的物件上。**那些斷言從來沒有在跑。**

掃全檔找出 **8 處**：

```
7 處   本輪寫的
1 處   **前幾輪加的 `requested_path`**（repair-03 加的，一直都沒在跑）
```

全部改成傳 `failures`，值併進訊息字串。掃描確認殘留 0 處。

**這是同一個病的又一次：我交出的證據弱於宣稱。** 前幾輪是斷言被註解騙過、
執行紀錄可手寫、測試案例裡沒有要測的條件；這次是**斷言本身根本沒執行**。

## 3. 新的契約自我一致性檢查（五條，全部驗過承重）

```
必須有 canonical_source 且非空
必須有 derived_fields 且非空
**不得重新引入 derived_from**（那是相反方向）
canonical_source 不得同時是 derived_field（自我推導）
必須有 direction_ref 指向唯一宣告（不得自行重述）
derived_fields 必須正好等於 mode_definitions 宣告的那兩欄（加 governance. 前綴）
```

四個變異各自轉紅：

```
加回 derived_from        → FAIL
拿掉 direction_ref       → FAIL
拿掉 canonical_source    → FAIL
把 requested_path 改錯   → FAIL  ← 證明那條終於承重
```

## 4. 更正我上一輪的 Q2 答覆

你指出：

> 列上的 ownership／visibility 已不在讀取時承重，交付包應照此描述，
> 不能說三欄都只是「換地方承重」。

**接受。** 準確的描述是：

```
請求的三欄          仍然驗（request_problem 以契約映射比對）
列上的配對          **讀取時不承重**——完全不看
列上的 scope_mode   讀取時的唯一依據
```

而這正是 Owner 裁決的內容：配對是投影，沒有獨立權威。契約的
`authority_direction_rule` 把這件事寫成規則，而不是留給實作推斷。

## 5. 回歸

```
3a 164/164   3b 87/87   3c 508/508   upstream 5/5
三個 validator PASS   drift 9 files PASS
g6 32+6   verification_seam 10   promotion_to_record 15
promotion_repair_01 12   recall_bounded 36   mcp_tool_calls 16
correction 22   gate_parity 12   governance_derivation 6
```

## 6. 仍未處理

1. **`EMEM-GOVERNANCE-DERIVATION-REVIEW` 的 §0 已經是錯的敘述**，但我留著沒改
   ——那份是上一輪的紀錄，改它等於抹掉我判斷錯過的痕跡。本輪的 §0 做了更正。
2. **另兩個 scope mode 沒有產品入口**（你的 Q4：不需要補 fixture）。
3. `runtime.rb` 1200+ 行、evaluator 600+ 行。重構卡已開。
4. 交付包 `8dc988bd…` 是 `41f87d1` 打的，**不含本輪**。要重打。

## 7. 請你回答

```
Q1  §1 的四件事做完之後，契約還有別處同時宣告方向嗎？
Q2  §2 那 8 處我是用「掃全檔找第三個參數不是 failures 的呼叫」找出來的。
    其他 validator（drift／recall pack／resource evaluator）要不要也掃一次？
Q3  §3 的五條檢查，有哪一條可以在不改契約的情況下被繞過？
Q4  §4 的描述現在準確了嗎？
```
