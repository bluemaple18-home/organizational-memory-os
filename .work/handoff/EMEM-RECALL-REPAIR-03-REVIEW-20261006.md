# repair-03 複審交付包｜移除可偽造的 execution log

```
base       a15d76c（上一輪 review 的 commit）
review     1178c6d
card       .work/CARD-PERSONAL-RECALL-BOUNDED-20261005.md
輪次        第 3 輪 review → repair-03。**收斂，但見 §4 的同根因兩連**
```

## 0. 結論

**一條 P1、兩條 P2 全部修掉，三條我都自己先重現過。沒有爭論。**

P1 不是修補，是**把我自己發明的那條路整個移除**。理由見 §1。

## 1. P1：外部 execution log 可直接偽造

### 我自己重現

```
手寫 15 行 TSV（9 個工具名 ＋ 6 個子命令），一個 suite 都沒跑
→ surface_coverage 5/5 全綠，0.0007 秒
```

### 這支已經連續兩輪因同一個原因被退

```
v1（repair-01）  掃測試原始碼 → 一行註解就算覆蓋
v2（repair-02）  信任外部紀錄 → 手寫 TSV 就算覆蓋
```

**兩次的根因是同一個：證據弱於宣稱。** 所以我沒有做第三次修補。

### 修法：永遠自己 spawn，沒有第二條路

```ruby
File.write(log, "")        # 每輪從空白開始，舊檔不可能造成假綠
SUITES.each { ... }        # 自己 spawn
raise unless st.success?   # suite 沒正常結束就不據以判斷
```

**為什麼不做你提的 run-scoped receipt**：run ID 必須由**本輪的 gate** 產生、
外部 runner 無法預知，所以它終究得由 gate 啟動——繞回同一件事。
於是最小且誠實的做法就是永遠自己 spawn。

### 那條快路徑是我自己發明的

**沒有人要我省那八分鐘。** 我為了讓 gate 跑得快，把它從「執行證明」降級成
「願意相信的快取」——正是它存在理由的反面。

所以另加一條原始碼斷言，把「不要再發明快路徑」寫成會轉紅的規則：

```ruby
assert_equal 0, src.scan(/ENV\["OMOS_SURFACE_LOG"\]/).size
assert_includes src, "File.write(log, \"\")"
```

### 驗證

```
偽造的紀錄現在完全無效：481 秒（真的跑了 3b ＋ 3c ＋ mcp_tool_calls）
```

## 2. P2：byte trimming 後 stale notice 沒重算

你的實測 `selected_stale=0` 卻 `stale_notice=true`，我重現了。

修法：**所有 notice 都移到 `assemble_pack` 裡、依最終 `selected` 算**。
那支每輪重組都會被呼叫，所以自然跟著最終結果，不會有「算完才裁切」的時序。
零結果的 notice 也一併移進去（只有組裝時才知道最終 selected 是否為空）。

修後：`selected=17 selected_stale=0 stale_notice=false`。

## 3. P2：上限報告與實際原因不完整

### 原因分開數、分開講

```
omitted_by_reason = { context_budget: 0, selected_limit: 0, pack_bytes: 3 }
notice            = 「3 筆因為整包超過 64000 bytes 被裁掉（產品定，無法放寬）」
```

上一版三種原因都寫成「因為 context budget 沒放進來」，於是筆數上限擋下的
資料被講成字元數不夠——**呼叫端會去調錯的旋鈕**，而且筆數與位元組上限是
產品定的、根本調不動。所以 notice 現在明說哪些無法放寬。

### 四道上限 ＋ 實際位元組都報出來

```
limit=20000  selected_limit=20  pack_byte_limit=64000  covered_ref_limit=50
pack_bytes=62462
```

上一版只報兩道，我卻在 repair-02 的交付包寫「三道都報出來」——**那是過度
宣稱，我沒有逐欄對照就寫了那句話。**

## 4. Q2：更正「內容位址可重算驗證」的宣稱

你指出：覆蓋清單截斷後無法從 pack 重算完整的 `permission_decision_ref`，
所以舊宣稱不成立。**接受。**

pack 新增 `permission_decision_ref_recomputable_from_pack`（= `!truncated`），
把實際情況說出來而不是留著一句證明不了的話，並補一條測試鎖住它。

## 5. Q4：你預測的三個假綠，逐一補反證

| | 你指出的退化路徑 | 新測試 |
|---|---|---|
| ① | 覆蓋清單只輸出 selected refs 仍會綠 | 要求填滿到 `min(total, 50)`，且 `emitted.size > selected.size` |
| ② | budget 報告沒驗 covered-ref limit | 四道上限 ＋ `pack_bytes` ＋ `omitted_by_reason` 的三個 key 全驗 |
| ③ | stale notice 沒有「裁切後只依最終 selected」的反證 | 先斷言這個案例**真的觸發裁切**，再比對 notice 與最終 selected 一致 |

另加一條：筆數上限不得被報成 `context_budget` 問題。

**五條新測試各帶前置條件斷言**（例如「這個案例必須真的觸發位元組裁切」），
否則它們會在不該綠的情況下綠——那正是 Q4 這一類問題的成因。

## 6. 收斂判定

```
第 1 輪  P1×5  P2×3
第 2 輪  P1×1  P2×1
第 3 輪  P1×1  P2×2     ← 規模持平，但 P1 是同一支斷言的第二次

產品側（recall.rb）：第 2 輪的 pack 爆量 → 本輪只剩 notice 時序與報告完整度，
                     都是 P2，沒有新的 P1 → **收斂**
測試側（surface_coverage.rb）：同一支連兩輪 P1，根因相同
                     → **不再修補，整條移除可偽造的路**（§1）
```

**我把這兩側分開判定**，因為合在一起看會把「產品在收斂」和「我的斷言在重複
犯同一個錯」混成一句話。

## 7. 回歸

```
3a 164/164   3b 87/87   3c 508/508   upstream 5/5
三個 validator PASS   drift 9 files PASS
g6 32+6   verification_seam 10   promotion_to_record 15
promotion_repair_01 12   recall_bounded 33   mcp_tool_calls 13
surface_coverage 6（481 秒，真的 spawn）
```

六個變異各自轉紅、還原後全綠：stale notice 改回裁切前判定／覆蓋清單退化成
只列被選中／筆數上限算進 context_budget／不報 covered_ref_limit／不報實際
pack_bytes／可重算宣稱永遠說 true。

## 8. 仍未處理

1. **`CLI_COVERED_ELSEWHERE` 的五支**要把 3a／3c 的 CLI 呼叫改走記錄 helper
   才能觀測。另卡。
2. **`CLI_COVERAGE_DEBT` 的六支**仍無端到端測試（你同意不必本輪補齊）。
3. **`surface_coverage` 要跑八分鐘**。我不再嘗試讓它變快——上一次嘗試就是
   P1 的來源。若要加速，正確做法是減少 3c 的重複工作，那是另一張卡。
4. **三道上限的數值**（64000／20／50）依你的 Q1 定位為 provisional policy，
   程式註解與交付包都不宣稱是實測安全值。
5. 分詞、`relevance` 權重、`runtime.rb` 941 行、召回的真人驗收、
   `closeouts.interview` 的召回——均如前輪。

## 9. 請你回答

```
Q1  §1 的「永遠自己 spawn」有沒有仍然可以不執行就綠的路？
Q2  §2 把所有 notice 移進 assemble_pack，有沒有造成別的時序問題？
Q3  §5 的「前置條件斷言」是否足夠，還有哪條測試可能在不該綠時綠？
Q4  產品側（recall.rb）本輪只剩 P2，你認為它可以收了嗎？
```
