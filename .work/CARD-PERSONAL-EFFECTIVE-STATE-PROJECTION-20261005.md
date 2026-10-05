---
id: PERSONAL-EFFECTIVE-STATE-PROJECTION-20261005
status: DONE（2026-10-05，與召回同一輪做掉；待 review）
type: implementation
lane: single（CC 做全部，GPT review）
traces: 升格卡 review 的 P2（reviewer 2026-10-05）
---

# 一筆提案「現在到底是什麼狀態」要有單一來源

## 為什麼

store 是 append-only，所以 candidate 列上的 `candidate_status` 永遠是**建立
當時**的 `PROPOSED`；升格不會、也不該回去改它。於是「現在被接受了」這件事
必須從 Record 的 `origin_candidate_ref` 反查。

升格卡只在 `review_queue` 做了這個反查（不做的話同一筆會每週被重問，是功能性
失效）。**其他讀出路徑沒做**，所以 `inbox list` 仍把已升格的那筆顯示成
`PROPOSED`。

reviewer 的原話：

> 保留原 Candidate 列可以接受；但應建立單一「effective candidate state」投影
> 供 inbox、review queue、read 共用。目前 `inbox list` 仍會把已升格者顯示為
> `PROPOSED`，是 P2。

## Scope

```
S1  一支投影：candidate_ref → effective state
    依據 = candidate 列 ＋ VerificationReceipt ＋ AcceptanceReceipt ＋ Record
S2  review_queue 改用它（移除本地的 promoted 反查，避免兩份邏輯漂移）
S3  inbox list 改用它
S4  CLI 的 read／inbox 輸出顯示 effective state，不是建立當時的值
S5  MCP 的 personal_memory_read 一併（它現在回原始列）
```

## 不做

- 不改 candidate 列（append-only 的前提不動）
- 不新增資料表、不新增 writer
- 不在投影裡做授權判斷（授權仍在 Runtime）

## Acceptance

```
A1  升格後 inbox list 不再顯示 PROPOSED
A2  review_queue 與 inbox 用的是**同一支**投影（原始碼斷言：只有一個實作）
A3  拒絕（DECLINED）之後仍顯示為提案——拒絕不是終局
A4  查核 FAIL 之後顯示為提案，且看得出查核失敗過
A5  變異：把投影改回讀 candidate_status，上述各條轉紅
```
