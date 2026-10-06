---
id: PERSONAL-CONSENT-FLOW-REFACTOR-20261006
status: DEFERRED
type: refactor
lane: single（CC 做全部，GPT review）
traces: 更正卡 review 第 4 輪 Q4（reviewer 裁決：另列 DEFERRED，不阻塞本卡）
---

# 把「需要使用者同意才生效」抽成一條共用流程

## 為什麼開這張卡

更正那張卡連四輪被退，根因都是同一句：**升格有的 gate 沒套到更正**。

```
subject 綁定         → 補一條判斷
store 的唯一性       → 補一條判斷
原子落地＋精確重放   → 補兩條判斷
完整解析             → 若再補一條，第五條還是會漏
```

reviewer 點破為什麼補不完：

> 八條清單的固定數量只能證明八條沒少，不能證明 gate inventory 完整

真正的原因是**兩條路徑各有一份判定**。清單是人維護的，追不上。

## 但現在**不做**（reviewer 的 Q4 裁決）

> 共用流程重構另列 DEFERRED，不阻塞本卡。目前沒有 measured gap，
> 現在抽整條 workflow 會擴大風險。

而且 reviewer 的 Q1 回答確認了現況：

```
acceptance_request! 與 Acceptance.problem   已經是重用同一實作
原子落地與 replay                           產物不同，本來就不必強求同一組程式
→ 其餘平行處目前**沒有找到可利用缺口**
```

本卡已共用的部分（repair-03）：`VerificationReceipt` 的解析。

## 觸發條件（任一成立就開工）

```
① 出現**第三條** consent 流程（例如組織層升格）
② 再次找到具體的 parity 缺口（不是推測，是可重現的反例）
③ 需求同時要改兩條路徑
```

**在觸發之前不得主動做。** 這張卡存在的目的是讓那三個條件被記住，
而不是排進下一輪。

## 若要做，範圍會是

```
S1  抽出共用流程：查核解析 → 必須問過 → consent 判定 → 原子落地
S2  兩條路徑只提供差異：subject kind、要落地哪幾列、狀態如何推導
S3  精確重放的判法統一（目前升格比 row 存在、更正比 id）
S4  gate_parity 從「兩側各驗一次」改成「驗共用流程一次 ＋ 驗差異」
```

## 不做

- 不在重構中改任何行為
- 不把 `gate_parity` 刪掉——它是行為層的保護，重構後仍要綠
