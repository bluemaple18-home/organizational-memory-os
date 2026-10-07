# 重構 S0＋S1 複審交付包

```
base     5cee7a7（S0 已提交為 5cee7a7）
card     .work/CARD-PERSONAL-RUNTIME-REFACTOR-20261005.md
實作模型  Sonnet 5.5
```

## 結論

**S0 完成、S1（更正切片）完成，行為不變。** runtime.rb 1313 → 970 行。
本片 review 過了才做下一片。

## S0：先關掉的陷阱

`conformance_3a` 原本用 `public_instance_methods(false)` 枚舉收 `kind:` 的入口。
改成 `(true)`，並加下限（至少 2 個）；`manifest/3a.txt` 已登記。

反驗（`write_row` 搬進 module 且對 Record 不拒絕）：

| 枚舉 | 結果 | 說明 |
|---|---|---|
| 新 `(true)` | 162/165，**枚舉檢查自己轉紅** | 入口清單看得到 `[:write_row, :write_row_unchecked]` |
| 舊 `(false)` | 162/165，**枚舉檢查沒轉紅**（看不見） | 只有新加的下限轉紅（剩 `[:write_row_unchecked]`） |

⚠️ 誠實說明：這個變異另有 `generic write` 與 `偽造 receipt` 兩條會獨立擋下，
所以「舊枚舉看不見」不代表整個套件看不見；S0 保護的是這兩條都沒覆蓋的入口。

## S1：更正切片

- 新檔 `lib/omos/runtime/correction_slice.rb`（362 行），`Runtime` 以 `include CorrectionSlice` 接上。
- **逐字搬移**：原 786–1130 行共 345 行，縮排恰好 +2、內容逐字相同（程式比對過）。
- 巢狀在 `class Runtime` 內，讓不加前綴的常數照原詞法範圍解析；頂層 module 會 NameError。
- 方法仍從 `OMOS::Runtime` 叫得到（owner 變成 slice），`Runtime::CORRECTION_*` 常數仍可用，
  private 方法仍是 private。

## 唯一動到的測試（請特別看）

`gate_parity.rb` 的 `test_the_correction_path_reuses_the_shared_receipt_parser` 原本**寫死**
讀 `runtime.rb` 與 4 格縮排，搬移當下直接斷掉。改成用
`Runtime.instance_method(:correction_verification!).source_location` 找方法現在在哪個檔案，
結尾 `end` 用定義行自己的縮排去配。**覆蓋範圍沒有變小**，而且之後再搬也不會再斷。
反驗：把共用 parser 呼叫換成自己寫的判定 → 該測試轉紅；還原 → 綠。

## 變異（透過原入口）

| 變異 | 原入口結果 |
|---|---|
| 拿掉 3 處 `assert_target_effective!` | `correction.rb` 3 failures **（`conformance_3c` 508/508 沒抓到）** |
| 共用 parser 呼叫改名 | `gate_parity.rb` 1 failure＋8 errors（NoMethodError） |
| 共用 parser 換成自己的判定 | tripwire 單獨轉紅 |

註：第一個變異只有 `correction.rb` 抓得到，`conformance_3c` 沒有覆蓋「對已作廢紀錄再更正」。
這是既有覆蓋範圍，本片沒有改動，只是記下。

## 回歸（全綠）

3a 165／3b 87／3c 508／upstream 5；三個 validator；drift 9 files；g6 32+6；
verification_seam 10；promotion_to_record 15；promotion_repair_01 12；recall_bounded 36；
mcp_tool_calls 16；correction 22；gate_parity 12；governance_derivation 6；`git diff --check` PASS。
從包裝後的內容實際安裝：doctor 25 OK／5 WARN／0 FAIL（確認安裝器 `cp_r` 會帶走新子目錄）。

`surface_coverage`（自己 spawn、約 16 分鐘）背景執行中，結果另補。

## 沒做的

- 沒動 evaluator、`write_row` 系列、授權 seam（卡片「不可動」）。
- 沒有為了「更完整」新增 registry、base class 或改任何行為。
- 其餘四組（查核、確認、升格、拒絕 caller）下一片再做，等本片 review。

## 請 review 看

1. `gate_parity` 的改法是否算「覆蓋沒變小」？
2. 逐字搬移是否需要你自己再比一次？指令：
   `git diff --color-moved=zebra -w 5cee7a7 -- product/personal-memory/lib/omos/`
