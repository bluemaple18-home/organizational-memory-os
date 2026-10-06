# repair-02 複審交付包｜pack 大小上限 ＋ surface coverage 改成執行證明

```
base       c3a5d81（上一輪 review 的 commit）
review     a15d76c
card       .work/CARD-PERSONAL-RECALL-BOUNDED-20261005.md
輪次        第 2 輪 review → repair-02。**收斂中**（見 §4）
```

## 0. 結論

**一條 P1、一條 P2 都修掉，沒有爭論。** 兩條我都自己先重現過。

**P2 打中要害**：我立 `surface_coverage.rb` 正是為了防「宣稱的事沒被證明」，
結果它自己就是——掃原始碼，註解也算覆蓋。那不是小瑕疵，是同一個病。

## 1. P1：pack 完整大小沒有上限

### 我自己重現的數字

```
600 筆「知識」兩字內容，context_budget=20000
→ 報 used 7090/20000，實際 JSON **700 KB**
（你用 5000 筆得到 5.3 MB，同一條路）
```

原因：budget 只累計**內容字元數**，而 pack 會在六個陣列裡重複展開每一筆的
ref 與 metadata。報表說只用了三分之一，實際已經爆量。

### 三道上限，都由產品定

```
MAX_PACK_BYTES         = 64_000   完整序列化後的硬上限（真正的保護）
MAX_SELECTED_MEMORIES  = 20       筆數上限（metadata 是逐筆長出來的）
MAX_COVERED_REFS_EMITTED = 50     覆蓋清單本身也要有界（5000 個 ref 就 350KB）
```

超過一律**整筆略過並說明**，不截斷內容——截斷會讓人讀到半句話卻以為是全部。

### 覆蓋清單截斷時保住不變式

`permission_decision_covered_memory_refs` 截斷時**先放進每一筆被選中的 ref**，
否則 `decision_scope_covers_selected` 這條不變式無法被檢查。另給
`permission_decision_covered_count` 說出真正的總數，並出 notice。

這是刻意的表示法選擇，寫在程式註解裡，不是漏掉。

### 修後

```
600 筆 → 700 KB 變 26 KB，selected=20，兩條 notice 說明被擋在哪
budget_usage 現在把三道上限都報出來（limit／selected_limit／pack_byte_limit）
```

### 測試走兩側（你明確要求）

```
recall_bounded          300 筆兩字 → 位元組在上限內、有 BUDGET_OMITTED notice
                        120 筆 → 覆蓋清單 ≤ 50、count=120、truncated=true、
                                 且被選中的全部仍在列出的清單裡
mcp_tool_calls          200 筆兩字 → 真的走 MCP，回覆在上限內
                        20 筆中文長內容 → **位元組那一道單獨承重**（見 §3）
```

## 2. P2：surface coverage 改成執行證明

### 你指出的缺陷成立

```ruby
# client.call_tool("personal_memory_recall", {})
```

一行註解就符合第一版的正規式。你實測 `comment_only_matches: true`。

### 改法：執行期紀錄

`Support.record_surface` 在**真的被呼叫**時寫進 `OMOS_SURFACE_LOG`；
斷言去讀那份紀錄。**註解寫不出紀錄。**

另加一條測試 `test_a_comment_cannot_count_as_coverage`，裡面就放著你用來
打破第一版的那個反例（一支不存在的工具名寫在註解裡），斷言它不在紀錄中。

### 兩條取得紀錄的路，結果形狀相同

| | |
|---|---|
| 外部已給非空紀錄檔 | 直接讀。完整跑一輪測試時設一次 `OMOS_SURFACE_LOG` 即可，**0.3 秒**。這是你建議的「測試結果 manifest」 |
| 沒有 | 自己 spawn SUITES。正確但**約八分鐘**（要整個跑 3b／3c） |

**刻意不提供第三條「找不到就當成全部覆蓋」的路** —— 那會讓它在沒設環境變數
時靜默變成空檢查，正是它要防的那件事。

### 九支工具現在都是真的執行證明

納入 3b（五支既有工具 ＋ Codex 的 bind tool）與 3c（唯一透過 MCP 關帳的
suite，所以 `personal_memory_closeout` 要靠它）。

**這一步照出一件你沒找到的事**：`personal_memory_closeout` 原本也不在
`mcp_tool_calls` 的覆蓋裡——納入 3c 之後才齊。

### CLI 誠實分兩類，不混為一談

```
CLI_COVERAGE_DEBT      write journal schedule closeout uninstall rollback
                       → 真的沒有端到端測試。**只能縮不能長**
CLI_COVERED_ELSEWHERE  status review install setup doctor
                       → 3a／3c 確實執行過，但那些 suite 直接用 Open3 叫 exe、
                         沒經過會記錄的 helper，所以**這個機制觀測不到**
```

兩類要做的事不同（① 補測試、② 把那些 suite 改走記錄 helper），混成一個清單
會讓「已經測過」和「沒測過」看起來一樣。兩個清單都不得包含已被觀測到的項目，
否則轉紅——避免它們變成放寬條件的地方。

## 3. ⚠️ 一件我自己抓到的過度宣稱

加完「200 筆兩字走 MCP」那條之後，我本來在 commit 裡寫「MCP 側也證明了」。

**變異測試顯示那是假的**：拿掉位元組上限的迴圈，那條仍然全綠——因為擋住它的
其實是**筆數上限**，位元組那一道根本沒被觸發。

所以我補了一條把位元組單獨逼出來的案例：筆數在上限內（20 筆），但中文內容
讓序列化超標（UTF-8 一個中文字三 byte，所以字元數還在 budget 內、位元組已爆）。
拿掉迴圈 → `Expected 72797 to be <= 64000` 轉紅。

**寫出來是因為**：如果我沒跑那個變異就交，這份交付包會帶著一句證明不了的話。

## 4. 收斂判定

```
第 1 輪  P1×5、P2×3
第 2 輪  P1×1、P2×1          ← 規模縮小
根因     本輪兩條各自獨立（metadata 未計入 budget／斷言只掃原始碼），
         與第 1 輪的五條都不同根因
判定     **收斂**
```

本輪沒有「再補一個 if」形狀的修法：P1 是加一道完整序列化的量測，
P2 是換掉證明方式。

## 5. 回歸

```
3a 164/164   3b 87/87   3c 508/508   upstream 5/5
三個 validator PASS   drift 9 files PASS
g6 32+6   verification_seam 10   promotion_to_record 15
promotion_repair_01 12   recall_bounded 28   mcp_tool_calls 13
surface_coverage 5
```

四個變異各自轉紅、還原後全綠：拿掉序列化上限迴圈（recall ＋ MCP 兩側）、
拿掉筆數上限、覆蓋清單不截斷、執行紀錄不寫（surface 轉紅）。

## 6. 仍未處理

1. **`CLI_COVERED_ELSEWHERE` 的五支**要靠把 3a／3c 的 CLI 呼叫改走記錄
   helper 才能觀測。另卡。
2. **`CLI_COVERAGE_DEBT` 的六支**仍無端到端測試（你同意不必本輪補齊）。
3. **分詞**：中文 substring 比對會誤命中，只做長度過濾。
4. **`relevance` 的排序權重**是我選的，沒有上游依據。
5. **`runtime.rb` 941 行**，重構卡已開。
6. **召回沒有真人驗收**（需要 G6 腳架）。
7. **`closeouts.interview` 的召回**未開卡。

## 7. 請你回答

```
Q1  三道上限的數值（64000／20／50）是我選的，有沒有該有的依據被我漏掉？
Q2  §1 的覆蓋清單截斷表示法（先保住被選中的 ＋ 另給總數）可接受嗎，
    還是你認為那等於弱化了 decision_scope_covers_selected？
Q3  §2 的執行紀錄機制，有沒有辦法在不執行的情況下偽造那份紀錄？
Q4  §3 那類「變異不轉紅」的情形，還有哪幾條測試可能有同樣問題？
```
