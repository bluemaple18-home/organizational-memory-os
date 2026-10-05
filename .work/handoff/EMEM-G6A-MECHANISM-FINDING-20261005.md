# G6-a 機制定案 — `-c` 與 `--resume <id>` 行為不同

```
status   機制已定案（純觀測，未改任何程式）
date     2026-10-05
證據     .work/evidence/g6a/round1.log、round2.log
base     main c1e32e3
```

## 0. 結論：**兩邊先前的描述都不完整**

| | 先前說法 | 實際 |
|---|---|---|
| B 線 | 「MCP 保留啟動 ID」 | 對 `--resume <id>`**成立**，對 `-c`**不成立** |
| A 線（我） | 「MCP 每個行程換新 id」 | 對 `-c`**成立**，對 `--resume <id>`**不成立** |

**真正的機制是：`-c` 與 `--resume <id>` 是兩種不同的東西。**

```
場景順序：  startup  →   -c    →   -c    →  --resume <原 id>
MCP  id  =  原         新       新        **原**
HOOK id  =  原         原       原         原
```

兩輪獨立重現，結果一致（`round1.log`、`round2.log`）。

## 1. 關鍵事實

```
① hook 永遠回報「原始 session id」      —— 三種場景、兩輪、全部一致
② MCP 行程每次都重啟                    —— pid 8510 → 8645 → 8937，各不相同
   所以**不存在「MCP 重用舊行程」的情形**，那個分支不用考慮
③ claude -c          MCP 拿到**全新 id** → 與 hook 不符 → binding 斷
④ claude --resume <id>  MCP 拿到**原 id** → 與 hook 相符 → **binding 正常**
⑤ 時序：MCP 先啟動，hook 後執行（resume 時 MCP :35、hook :36）
```

## 2. 這改變了 G6-a 的範圍與嚴重度

**先前（含我的 review）把它寫成「接續 session 完全讀不到記憶」—— 那過重了。**

正確的範圍：**只有 `claude -c`（continue）會斷。**
`claude --resume <session-id>` 一直是正常的。

### 這給出一個立即可用的緩解

**使用者用 `--resume <id>` 而不是 `-c`，現在就讀得到記憶。**
那不是修好，但它把「完全不能接續」縮小成「某一個旗標不能用」。

## 3. 對修法的輸入

```
不用再區分「MCP 重啟 vs 重用」—— 事實②證明永遠是重啟，沒有重用分支。
真正要解的是：-c 時 MCP 的 CLAUDE_CODE_SESSION_ID 是一個**新造的 id**，
而 hook 寫的紀錄是用**原始 id** 當鍵。
```

**所以 `CLAUDE_CODE_SESSION_ID` 在 `-c` 下不是「邏輯 session 的身分」，
而是「這次啟動的身分」。** 它不能單獨當查找鍵。

B 線先前已觀測「MCP request metadata 沒有另一個 session ID 來源」，
那個觀測仍然成立 —— 所以在 `-c` 下，MCP 行程內**目前沒有**取得原始 id 的管道。

**我不建議**用 cwd／latest session／模型自填去補（那是讓模型自報身分的變形）。
**可考慮的方向**（B 線裁量，我不越界提實作）：

- 把 `-c` 當成「不受支援的接續方式」，明確 fail closed 並在錯誤訊息裡告訴使用者
  改用 `--resume <id>` —— 這與現況行為一致，只是把它變成**有解釋的**拒絕
- 或由 hook 經 `CLAUDE_ENV_FILE` 之類的原生管道把原始 id 交給後續行程
  （Codex 在腳架修補已用過這個機制，可行性已知）

## 4. 證據與重現

```
.work/evidence/g6a/round1.log   startup → -c → --resume
.work/evidence/g6a/round2.log   startup → -c → -c → --resume
.work/evidence/g6a/hook.sh.txt  wrapper（記 UTC ＋ pid ＋ payload session_id／source）
.work/evidence/g6a/mcp.sh.txt   wrapper（記 UTC ＋ pid ＋ CLAUDE_CODE_SESSION_ID）
```

**pid 是這次的關鍵觀測** —— 沒有它就分不出「行程重啟拿到新 id」與
「行程重用保留舊 id」。先前兩邊的描述分歧就是因為缺這一欄。

## 5. 範圍聲明

- 本文**只定案機制**，未改任何程式、未修 G6-a。
- 用的是 `main c1e32e3` 裝出來的沙箱 artifact；真實家目錄的殘留空 DB 未動。
- 不得據此宣告 G6 完成；step 5／6 的完整驗收仍只覆蓋單一 startup session。
