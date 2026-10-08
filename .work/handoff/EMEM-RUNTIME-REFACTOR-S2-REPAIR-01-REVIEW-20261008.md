# 重構 S2 repair-01 複審交付包

```
base     1cb9895（S2，NO_GO：P1×1、P2×1）
review   f197a4c
```

## 結論

兩條都成立，已修。都是「切片目錄未納入掃描」，而且我上一輪用 `grep "runtime.rb"`
找漏網，**漏掉了沒寫出檔名的**——這個找法本身就有盲點，這次改了找法（見下）。

## 修了什麼

| | 位置 | 問題 | 修法 |
|---|---|---|---|
| P1 | `correction.rb` 的 `test_nothing_in_the_correction_path_deletes_a_row` | 清單含 `runtime.rb` 卻沒有切片；更正實作已在 `correction_slice.rb` | 清單加 `runtime/*.rb`（glob）＋涵蓋下限 |
| P2 | `conformance_3a` C6「不得注入 presence double」 | glob 是 `lib/omos/*.rb`，不含 `runtime/` | 改 `**/*.rb`、保留相對路徑；另加一條涵蓋下限（已登記 manifest） |
| 加碼 | `governance_derivation` 的「不寫死配對」 | 只掃 inbox／recall／cli／mcp_server，沒掃 runtime 與切片 | 加入 runtime.rb 與切片 |

「加碼」那條**不是搬移造成的**（搬之前就沒掃 runtime），是同類缺口，順手補。已驗證不會誤報。

## 反驗（reviewer 給的同一個變異，皆確認已套上）

| 變異 | 修後結果 |
|---|---|
| `correction_slice.rb` 加 `DELETE FROM memory_rows` | `test_nothing_in_the_correction_path_deletes_a_row` **1 failure** |
| `acceptance_slice.rb` 加 `self.presence = double` | `conformance_3a` **166/167**，C6 轉紅 |
| `acceptance_slice.rb` 寫死 `"EMPLOYEE_OWNED"` | `governance_derivation` **1 failure** |

## 這次改了找法：盤點「所有讀 lib 原始碼的地方」，不靠檔名

上一輪我用 `grep "runtime.rb"`，這次改成找所有 `File.read／readlines／Dir[...]` 且路徑含 `lib`
的地方，**逐個分類**（reviewer 可對照核對）：

| 類別 | 位置 | 狀況 |
|---|---|---|
| **已修** | correction.rb:611、conformance_3a C6（~994）、governance_derivation:84 | 見上 |
| **上一輪已改** | 3a 舊錯碼／C7 兩條／oracle、promotion_to_record:308 | 用 `RUNTIME_SRC`／glob |
| **本來就遞迴** | 3a:220（Ripper 呼叫者）、3a:884、3c:4020、3c:4075 | `lib/**/*.rb`，無盲區 |
| **讀的檔沒被搬** | evaluator（3a:297/300）、evidence_snapshot（3a:595/598）、cli／mcp_server（3a:430、963、3c:4397/4634）、presence、schedule、installer、host_config、verification、recall、effective_state | 不受影響 |
| **無關** | 3c 的 `readlink／Dir.children`（讀安裝目錄不是原始碼）、`scripts/lib/loop_return_contract.rb`（讀治理 evaluator） | 不受影響 |
| **看過但沒動** | recall_bounded:649（`origin_candidate_ref` 只能在 EffectiveState）：清單 review_queue／recall／inbox，**不含 runtime** | 搬移前就如此；升格寫入端合法地寫這個欄位，掃進去會誤報，沒動 |

**限制要講清楚**：這份盤點是我手工分類的，不是機器證明完整。它依賴「讀原始碼一定會用
`File.read／readlines／Dir`」這個假設；若有人用 `require` 後 `source_location` 之類方式讀，
這個找法找不到。你可以用同樣的條件再掃一次：

```
grep -nE "(File\.(read|readlines|foreach)|Dir\[|Dir\.glob|Dir\.children)" test/*.rb scripts/*.rb scripts/lib/*.rb | grep -E "lib|omos|ARTIFACT_ROOT"
```

## 回歸（全綠）

3a 167（+1 條新下限）／3b 87／3c 508／upstream 5；三個 validator；drift 9 files；g6 32+6；
verification_seam 10；promotion_to_record 15；promotion_repair_01 12；recall_bounded 36；
mcp_tool_calls 16；correction 22（124 assertions）；gate_parity 12；governance_derivation 6（49 assertions）；
`git diff --check` PASS。

## 沒做的

沒有新增掃描框架或共用靜態 gate（你上一輪說過：第二次再出現才值得）。這已經是
「原始碼斷言對切片變盲」的第二輪，但兩輪的修法都是各自改掃描範圍，沒有新制度；
若下一片（查核）又出現第三次，我會提議一個共用 helper，而不是擅自做。

## 裁決（2026-10-08，Owner 指示收尾）

**GO，S2 收尾。** 外部 review 對 `f197a4c` 的結論：先前 P1、P2 都已關閉，沒有新的阻塞問題。

- P1（correction.rb 掃描漏切片）已修：Ruby 3.4.10／Bundler 實跑 22 runs／124 assertions／0 failures。
- P2（C6 掃描範圍）已修：改為 `lib/omos/**/*.rb`，有切片涵蓋下限；conformance_3a 167/167。
- 額外：gate_parity 12/88、promotion_to_record 15/74、`git diff --check` PASS。
- `bfbc86a` 相對 `f197a4c` 只補交付包的 review SHA，沒有改程式。

**不阻塞的 P3（不為 S2 開 Repair 02，下一張相關卡碰到時一起收）：**
1. `conformance_3a.rb:1008` 的 `rt_src` 直接 `File.read(runtime.rb)`，目前沒被使用，可清掉。
2. `governance_derivation.rb:86` 測試名稱寫「anywhere」，實際是 5 個固定檔＋`runtime/*.rb`；之後改成遞迴掃 `lib/omos/**/*.rb` 讓名稱與保證一致。
