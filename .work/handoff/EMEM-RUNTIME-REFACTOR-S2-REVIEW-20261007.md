# 重構 S2 複審交付包｜確認＋升格切片

```
base     64d77ce（S1，已 GO）
card     .work/CARD-PERSONAL-RUNTIME-REFACTOR-20261005.md
實作模型  Sonnet 5.5
```

## 結論

**S2 完成，行為不變。** `runtime.rb` 970 → 721 行（原 1313）。
S1 的 `surface_coverage` 6/6 已補（499 秒，exit 0）。S2 的 `surface_coverage` 尚未重跑。

## 做了什麼

- 新檔 `lib/omos/runtime/acceptance_slice.rb`（276 行）：確認＋升格，原 524–787 行共 264 行，
  縮排恰好 +2、內容逐字相同（腳本內建比對，通過）。
- **例外：6 個常數沒有跟著搬**，留在 `runtime.rb`（見下一節）。

## S2 踩到的兩個坑（請重點看）

### 1. 常數查找不跨兄弟 module

搬完 `correction` 16 個 error：`NameError: uninitialized constant ...CorrectionSlice::RECORD_KIND`。
`RECORD_KIND` 原本定義在被搬走的區段，更正切片用到它；Ruby 只看詞法範圍各層「自己的表」，
不會跨到兄弟 module。

處理：被多處用到的 6 個常數（`RECORD_KIND`、`ACCEPTANCE_*`、`RECORD_GATE_UNSATISFIED`）
**留在 `Runtime` 本體**，切片只放方法；`Runtime::X` 的外部寫法不受影響。
已確認 S1 的 5 個 `CORRECTION_*` 沒有被別處用到，沒有同類隱患。

### 2. 讀 `runtime.rb` 原始碼的斷言會對切片變盲（比第 1 個更重要）

這類重構最容易漏的靜默弱化：原始碼斷言只讀 `runtime.rb`，搬走的程式碼它就看不見，
**否定式斷言（「X 不得出現」）照樣 PASS**。逐一檢查後：

| 位置 | 狀況 | 處理 |
|---|---|---|
| `promotion_to_record`「只有一個建立 Record 的呼叫點」 | 搬完變 0，**測試紅**（底下的 `refute` 也已空轉） | 改掃本體＋所有切片 |
| `conformance_3a` 舊錯碼不得出現 | 綠但**盲** | 改掃本體＋切片 |
| `conformance_3a` C7 兩條措辭限制 | 綠但**盲** | 改掃本體＋切片 |
| `conformance_3a`「寫入路徑未引用 oracle」 | 綠但**盲** | 改掃本體＋切片 |
| `conformance_3a` Ripper `write_row_unchecked` 呼叫者 | 本來就 glob `lib/**/*.rb`，**無盲區** | 不動 |

用 glob 讀（`RUNTIME_FILES`），新增切片自動納入，不必記得改清單。
另加下限檢查「涵蓋所有切片檔」，防 helper 哪天退化回只讀 `runtime.rb`（已登記 manifest）。

**證明「舊的真的看不見、新的看得見」**（把違規內容藏進切片，變異皆確認已套上）：

| 變異 | 舊測試（只讀 runtime.rb） | 新測試 |
|---|---|---|
| 舊錯碼 `PMR_RECORD_REQUIRES_MATERIALIZER` 躲進 acceptance_slice | 0 條 FAIL | 轉紅 |
| `RuntimeLogOracle` 被引用（躲進 correction_slice） | 0 條 FAIL | 轉紅 |
| 第二條建立 Record 的路徑躲進 correction_slice | — | `promotion_to_record` 轉紅 |

## S2 自己的變異（透過原入口）

「使用者沒有明確同意也能升格」（讓 `ACCEPTANCE_NOT_GIVEN` 檢查永遠不拒絕）：

- `promotion_to_record` **2 failures**
- `promotion_repair_01` 0 failures、`conformance_3c` 508/508 **沒抓到**

這是既有覆蓋範圍，本片沒改，只是記下。

## 回歸（全綠）

3a 166（原 165＋1 條新下限）／3b 87／3c 508／upstream 5；三個 validator；drift 9 files；
g6 32+6；verification_seam 10；promotion_to_record 15（74 assertions）；promotion_repair_01 12；
recall_bounded 36；mcp_tool_calls 16；correction 22；gate_parity 12；governance_derivation 6；
`git diff --check` PASS。包裝後內容實際安裝：doctor 25 OK／5 WARN／0 FAIL。

## 沒做的

- 沒動 evaluator、`write_row` 系列、授權 seam。沒新增 registry 或 base class，沒改任何行為。
- 查核（verify_candidate! 那組）與「拒絕 caller」的另外兩個還在 `runtime.rb`，留給下一片。

## 請 review 看

1. 把 6 個常數留在 `Runtime` 本體，是否符合「逐字搬移」的意圖？（我認為是：搬的是方法，常數是共享的詞法環境。）
2. `RUNTIME_FILES` glob 加下限的作法，對「原始碼斷言對切片變盲」是否足夠？
3. 其他讀 `runtime.rb` 原始碼的地方是否還有我漏掉的？我是用 `grep "runtime.rb"` 掃 test/ 與 scripts/ 找到的 9 處。
