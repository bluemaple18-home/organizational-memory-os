# repair-02 複審交付包｜canonical_source 精確鎖定

```
base       6481d7a
review     0f5dd0f
card       .work/handoff/CARD-VISIBILITY-FIELD-SEMANTICS-CLEANUP-20261001.md
```

## 0. 結論

**兩條都修掉，而且兩條是同一個病的輕症：我宣稱「方向已鎖死」，實際只檢查非空。**

## 1. P1：canonical_source 沒有鎖定

```
把 canonical_source 改成 applicability.other_scope_mode（不存在的欄位）
→ validator 仍 PASS
```

我自己重現了。**權威來源可以靜默漂移到錯的地方，那句「鎖死」就不成立。**

修法：精確斷言 `== "applicability.scope_mode"`。

Owner 裁決的是**那一個特定欄位**，所以寫死它。要改方向就得同時改這條斷言 ——
**那正是我們要的摩擦**：方向是 Owner 裁決，不是實作細節。

## 2. P2：authority_direction_rule 可靜默消失

整段移除時 validator 仍 PASS。機器判定的方向不受影響，但本輪承諾「用欄位明訂
方向」的那段說明會消失。

修法：只驗非空字串，**不驗措辭** —— 措辭是人讀的，鎖死它只會擋住日後的澄清。

## 3. 反驗

```
canonical_source 改錯 → FAIL canonical_source 必須正好是 applicability.scope_mode
                              （Owner 2026-10-07 裁決）
authority_direction_rule 移除 → FAIL 必須保留 authority_direction_rule
```

## 4. 你的 Q2 回答我記錄在案，本輪不動其他 validator

> 其他三個 validator 值得做一次定點掃描，但不用擴成新框架。我已用 AST 掃過
> packaged governance drift／recall context pack／resource evaluator，
> 目前沒有發現第三參數不是 failures 的同類問題。

所以本輪**不順帶改它們**。觸發條件照你說的：若未來在第二支 validator 再出現
同類問題，才值得建立共用靜態 gate。

## 5. 回歸

```
3a 164/164   3b 87/87   3c 508/508   upstream 5/5
三個 validator PASS   drift 9 files PASS
g6 32+6   verification_seam 10   promotion_to_record 15
promotion_repair_01 12   recall_bounded 36   mcp_tool_calls 16
correction 22   gate_parity 12   governance_derivation 6
```

## 6. 這張卡的歷程（五輪）

```
10/05  卡片開出，列三個選項等 Owner
10/07  實作：配對改由 scope_mode 推導
       第 1 輪 NO_GO — 契約同時宣告兩個相反的 authority 方向
       → 升級 Owner，裁決「以 scope_mode 為準」
       第 2 輪 NO_GO — canonical_source 只驗非空；說明可靜默消失
       repair-02（本輪）
```

**途中我自己抓到 8 處從未執行的斷言**（第三個參數傳錯，失敗被丟進不會被檢查
的物件），其中 1 處是前幾輪加的 `requested_path`。那件事在
`EMEM-AUTHORITY-DIRECTION-REVIEW-20261007.md` §2。

## 7. 仍未處理

1. 交付包 `8dc988bd…` 是 `41f87d1` 打的，**不含本輪與前一輪**。要重打。
2. 真人驗收（升格那張的最後一格；可擴成完整一條鏈）。
3. `runtime.rb` 1200+ 行、evaluator 600+ 行。重構卡已開。
4. CLI 六支欠債、`closeouts.interview` 的召回、consent 流程共用重構（DEFERRED）。

## 8. 請你回答

```
Q1  §1 把 canonical_source 寫死在 validator 裡，可接受嗎？
    還是你認為該有一層間接（例如從別處讀）？
Q2  §2 只驗非空、不驗措辭，夠不夠？
Q3  這張卡可以收了嗎？
```
