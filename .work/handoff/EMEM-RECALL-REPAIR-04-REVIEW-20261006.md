# repair-04 複審交付包｜pack_bytes 固定點 ＋ stale 案例真的有 stale

```
base       1178c6d
review     e141636
card       .work/CARD-PERSONAL-RECALL-BOUNDED-20261005.md
輪次        第 4 輪 review → repair-04
```

## 0. 結論

**兩條都修掉。而且兩條是同一個病：證據弱於宣稱。**

- P1：`pack_bytes` 宣稱是實際大小，但量完才填進去 → 不是實際大小
- P2：我的 stale 測試宣稱證明「裁切後重算」，但案例裡**一筆 stale 都沒有**

第二條是我自己寫的測試，而且是我在上一輪為了回答你的 Q4 才加的。**我加了一條
證明不了它宣稱的事的測試，去回答「還有哪些測試可能假綠」這個問題。**

## 1. P1：pack_bytes 算到固定點

```ruby
bytes = settle_pack_bytes!(pack)   # 填進去 → 重量 → 直到一致
break if bytes <= MAX_PACK_BYTES || selected.empty?
```

固定點存在的理由寫在程式註解裡：填進去的數字**位數**只會離散變動，
一兩輪後「寫進去的值」與「寫進去之後的實際大小」就一致；跨位數邊界
（9999 → 10000）也只多一個字元。無法收斂時 **raise**——靜默回一個不準的
數字正是這一輪被退的原因。

### 我第一次重現時沒看出差異

用了兩千多 bytes 的 pack：`"null"` 剛好四字元、與四位數同寬，**大小不變**，
所以 `reported == actual` 仍然成立。換成 12 筆（44 KB）才露出
`44127` vs `44128`。

所以新測試帶一條前置條件：

```ruby
assert_operator actual, :>=, 10_000, "前置條件：pack 必須超過四位數，否則這條測不出差異"
```

另加一條把兩個不變式用 n = 1／5／25 各驗一次：

```ruby
JSON.generate(pack).bytesize == pack.dig("budget_usage", "pack_bytes")
JSON.generate(pack).bytesize <= MAX_PACK_BYTES
```

## 2. P2：stale 案例重做

照你指定的四個條件：真的有一筆 stale、排在尾端、裁切確實移除它、
最終沒有 stale 也沒有 `STALE_PRESENT`。

### 造 stale 的方式換過兩次，第一次被產品自己擋住

```
① 直接 UPDATE 那一列的 review_due_at
   → SQLite3::ConstraintException: in_place_record_overwrite
   產品用 trigger 擋住就地改列。**我的 fixture 手術被產品自己的保護攔下來**，
   這件事本身是好消息。

② 把時鐘往前推
   Runtime#recall 收 now:（與 ReviewQueue.due／ReviewLedger.build_done 同一
   慣例，不是為測試新造的接點）。一年後所有 Record 的複查期限都過了，
   而 Candidate 沒有 review_due_at 所以永遠不 stale——這個差異正好讓
   「只有一筆 stale」安排得出來。
```

### 前置條件也修過一次

第一版只放 3 筆，但 `EXCERPT_LIMIT = 800` 會把每筆內容截到八百字，
**根本觸發不了位元組裁切**，於是「必須真的裁切」那條前置條件直接失敗——
等於那條測試從頭就沒測到東西。改成 19 筆。

### 反向測試

```ruby
test_a_stale_memory_that_survives_trimming_does_produce_the_notice
```

**少了這條，「永遠不報 stale」也會讓正向那條綠。** 變異驗證：
把 notice 改成 `if false` → 這條轉紅。

## 3. 排序怎麼讓 stale 那筆落在尾端

```
ordering = [-相關度, Record 優先, -建立時刻]

intent = "知識 備份"
19 筆 Candidate 內容含兩個詞  → 相關度 2 → 排前面
1 筆 Record 內容只含「知識」   → 相關度 1 → 排最後（相關度優先於 kind）
```

所以位元組裁切從尾端丟，第一個被丟的就是那筆唯一的 stale。

## 4. 收斂判定

```
產品側 recall.rb
  第 2 輪  P1 pack 爆量
  第 3 輪  P2 notice 時序、報告完整度
  第 4 輪  P1 pack_bytes 自己沒算進去
  → 三輪都在「大小與報告的準確度」這一塊，但**不是同一個修法形狀**
    （加量測 → 移動 notice 計算點 → 加固定點迭代），而且每輪的洞更窄
  → **收斂**

測試側
  第 3 輪  斷言可偽造 → 移除可偽造的路
  第 4 輪  我新加的測試自己不承重
  → 根因相同（證據弱於宣稱），但對象不同（一個是機制、一個是案例設計）
```

**我把兩側分開報**，因為產品側確實在收斂，而我的測試設計連兩輪出問題——
合成一句話會把後者藏起來。

## 5. 回歸

```
3a 164/164   3b 87/87   3c 508/508   upstream 5/5
三個 validator PASS   drift 9 files PASS
g6 32+6   verification_seam 10   promotion_to_record 15
promotion_repair_01 12   recall_bounded 36   mcp_tool_calls 13
surface_coverage 6（507 秒，真的 spawn）
```

三個變異各自轉紅、還原後全綠：`pack_bytes` 回到先量再填、stale notice 改回
「曾經有過就報」、stale 一律不報（反向那條抓到）。

## 6. 仍未處理

1. `CLI_COVERED_ELSEWHERE` 的五支要把 3a／3c 的 CLI 呼叫改走記錄 helper。另卡。
2. `CLI_COVERAGE_DEBT` 的六支仍無端到端測試。
3. `surface_coverage` 要跑八分鐘。不再嘗試加速（上次嘗試就是 P1 來源）。
4. 三道上限的數值為 provisional policy，不宣稱是實測安全值。
5. 分詞、`relevance` 權重、`runtime.rb` 行數、召回真人驗收、
   `closeouts.interview` 的召回——均如前輪。

## 7. 請你回答

```
Q1  §1 的固定點迭代有沒有不收斂的輸入？上限 8 輪夠不夠？
Q2  §2 用 now: 推時鐘造 stale，有沒有讓測試與產品的時間語意脫鉤？
Q3  §3 的排序安排會不會因為將來改 relevance 權重而靜默失效
    （變成「裁掉的不是 stale 那筆」卻仍然綠）？
Q4  產品側可以收了嗎？
```
