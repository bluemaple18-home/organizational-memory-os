---
id: PERSONAL-RUNTIME-REFACTOR-20261005
status: CLOSED
type: refactor
lane: single（實作可用 Sonnet，Mainline＋GPT review）
model: Sonnet 可做 §可以動 的範圍；§不可動 不得交給任何模型自行判斷
traces: 升格卡 review（reviewer 2026-10-05：屬重構債，需另卡與變異重證）
---

# `runtime.rb` 919 行，拆它

## 事實

```
runtime.rb                           919 行（400 門檻）
personal_memory_resource_evaluator.rb 423 行（同一門檻，而且是 drift-gated）
```

`.agentskills/docs/coding-standards.md` 的硬上限經本 repo 的 CLAUDE.md 採用：
複雜檔 < 400。超過就是 Refactor-Mode 觸發，不是「繼續長」。

## 為什麼要另卡（reviewer 同意）

拆 drift-gated 的檔案不是搬程式碼：

- `personal_memory_resource_evaluator.rb` 在兩個位置必須逐位元組相同，
  拆檔要同步改 `GOVERNANCE_FILES` 與 `Installer::GOVERNANCE_FILES`
- 既有教訓（F-01，2026-09-09）：拆 validator 時「比對 stdout＋exit 相同」
  **不足以證明行為不變**——happy path 的 PASS 字串不會變，但原入口檢查的
  範圍會悄悄縮小。必須保留原檔名當 fail-closed aggregator，並**透過原入口**
  重跑變異
- `runtime.rb` 的 public 方法有結構性斷言（每個收 `kind:` 的都要拒 Record），
  移進 module 會讓 `public_instance_methods(false)` 看不到它們，等於默默削弱

## ⛔ 動手之前：先把一個陷阱關掉（S0，必做）

**這是整張卡最危險的一件事，而且它不會讓測試變紅。**

`test/conformance_3a.rb:97` 用 `public_instance_methods(false)` **枚舉**所有收
`kind:` 的入口，逐個確認它們都拒絕 `PersonalMemoryRecord`：

```ruby
kind_entries = OMOS::Runtime.public_instance_methods(false).select { |m| ... }
leaked = kind_entries.reject { |m| ... }
```

現在枚舉到 **2 個**：`write_row`、`write_row_unchecked`。

`(false)` 的意思是「只看直接定義在 Runtime 上的方法」。
**把 `write_row` 搬進一個 module 再 include，`(false)` 就看不到它了**
→ `kind_entries` 變成 0 → `leaked` 是空的 → **檢查照樣 PASS，而防護已經不覆蓋
任何東西。** 508＋164＋87 全綠，drift gate 全綠，什麼都抓不到。

這正是 F-01（2026-09-09）的同一個病：
「stdout 與 exit code 都一樣」不等於行為不變。

### S0 要做的兩件事

```
S0-a  把 (false) 換成 (true)，讓搬進 module 的方法仍被枚舉到。
S0-b  加一條下限斷言：收 kind: 的入口**至少 2 個**。
      數量掉到 0 或 1 就轉紅。
```

### S0-a 已實測，不用自己試

```ruby
module Moved
  def write_row(kind:, resource:, idempotency_key:, surface:); end
end
class Fake
  include Moved
  def other_entry(kind:, surface:); end
end
```

```
(false) 看到 = [:other_entry]                 ← 搬走的漏掉了
(true)  看到 = [:other_entry, :write_row]      ← 兩個都看到
```

真的 `Runtime` 現在兩種都是 `[:write_row, :write_row_unchecked]`，
所以**換成 `(true)` 不會改變現況的枚舉結果**，只會在搬動之後仍然看得到。

> `(true)` 會把 `Object` 的方法也掃進來，但那些沒有 `kind:` 參數，
> 被 `select` 濾掉了——上面的實測就是這個結論。

> 下限不能證明清單完整（這是上一輪 review 教的：固定數量只證明沒少，
> 不證明 inventory 完整）。它只負責擋住**靜默歸零**這一種失敗。

**S0 沒做完，不准搬任何一行。** 做完 S0 之後故意把 `write_row` 搬進 module，
`conformance_3a` 必須轉紅——紅了才證明 S0 有效，才可以開始 S1。

## ✅ 可以動

```
runtime.rb（1313 行）裡有清楚授權邊界的切片：
  查核        verify_candidate! / resolve_verification_receipt! / evidence_*_resolver
  確認        acceptance_question / acceptance_request! / accept_candidate!
  升格        materialize_record! / prepare_record! / build_record
  更正        propose_correction! / verify_correction! / correction_question /
              apply_correction! / correction_verification!
  拒絕 caller reject_caller_issued_receipt! / _acceptance! / _supersession!
```

## ⛔ 不可動（不是「晚點做」，是這張卡不碰）

```
personal_memory_resource_evaluator.rb（619 行）
  原因：它在兩個位置必須逐位元組相同（drift gate 9 files）。
        拆它要同步改 GOVERNANCE_FILES 與 Installer::GOVERNANCE_FILES，
        而 drift gate 擋得下「檔案不一致」，擋不下「原入口檢查範圍悄悄縮小」。
        它只是超標，沒有壞。風險報酬不划算。

write_row / write_row_unchecked
  原因：見 S0。除非 S0-a 改完並反驗過，否則搬它就是把防護關掉。

authorize! / identity_tuple! / read_rows / read_rows_projected
  原因：授權 seam。read_rows_projected 是 bounded projection 的唯一入口，
        剛通過真人驗收（EMEM-OWNER-ACCEPTANCE-RESULT-20261007）。
```

## Scope

```
S1  先列「哪些 seam 是真的」：查核／確認／升格／關帳／讀取／寫入
S2  只拆已有清楚授權邊界的那幾塊，不依行數切
S3  原入口保留為 aggregator，fail closed
S4  每個搬出去的切片都要有一個單點變異，透過**原入口**證明 RED→GREEN
S5  結構性斷言跟著調整，且不得因為方法搬家而失效
```

## 不做

- 不依檔案大小切（見 `organizational-memory-os-slice-decomposition-rule`）
- 不在重構中改任何行為
- 不順手「優化」判定順序——判定在交易之外、之前是 Owner 的核心約束

## 每個切片的收工條件（四條全過才算一片做完）

```
① 原入口保留，fail closed
   runtime.rb 仍是唯一入口，方法仍從 Runtime 叫得到。
   不得要求呼叫端改成 OMOS::Runtime::Verification.xxx。

② 透過原入口做單點變異，證明 RED
   在搬出去的切片裡改壞一個判斷（例如把一個 raise 拿掉），
   **從原入口**跑 conformance，必須轉紅。
   「搬完測試還是全綠」不是證據——那正是 F-01 的坑。

③ 變異要確認真的套上了
   多行 regex 常常靜默不套。改完先 git diff 看到那一行，再跑測試。

④ 全套回歸全綠
   3a 164 / 3b 87 / 3c 508 / upstream 5
   三個 validator、drift gate 9 files
   g6 32+6、verification_seam 10、promotion_to_record 15、
   promotion_repair_01 12、recall_bounded 36、mcp_tool_calls 16、
   correction 22、gate_parity 12、governance_derivation 6
```

## 一次做一片，一片一次 review

**不要一口氣拆五片再一起交。** 一片做完就停，附上②的 RED 證據與④的數字，
Mainline review 過了再做下一片。

理由：這個模組的 review 歷史是升格 2 輪、召回 5 輪、更正 4 輪、詞彙對齊 5 輪。
批次交付只會讓一個錯誤污染五片。

## 不得做的事

```
不得為了「做得更完整」擴成新的 module 架構、新的 registry、新的 base class。
  這是搬位置，不是重新設計。CLAUDE.md：NO_FUTUREWARE。

不得改任何行為。 這張卡的成功定義是「行為完全不變，檔案變短」。
  發現 bug 就記下來另開卡，不要順手修——順手修會讓②的變異證據失去意義。

不得降低任何斷言的覆蓋範圍。 包含把 public 改成 private、
  把枚舉改成列舉、把 (false) 的語意弄鬆。

不得碰 ~/.omos/personal-memory/personal.db（Owner 指示保留）。
不得 push。
```

## 給實作者的起手式

```bash
cd /Users/matt/Documents/ChatGPT/知識庫/product/personal-memory

# 先確認基線全綠（不綠就先停，不是你弄壞的）
for t in 3a 3b 3c upstream; do
  BUNDLE_GEMFILE=$PWD/Gemfile ruby -rbundler/setup test/conformance_$t.rb | tail -1
done

# S0 的現況數字：應該印出 2
BUNDLE_GEMFILE=$PWD/Gemfile ruby -rbundler/setup -Ilib -e '
require "omos/runtime"
R = OMOS::Runtime
puts R.public_instance_methods(false).count { |m|
  R.instance_method(m).parameters.any? { |t, n| %i[key keyreq].include?(t) && n == :kind } }'
```

**從 S0 開始。** S0 的反驗（故意搬 `write_row`，conformance_3a 必須紅）
沒看到紅色之前，不要動 S1。

## 進度（2026-10-12）

S2（確認＋升格＋更正）、S3（查核）、S4（closeout）均已 GO。`runtime.rb` 919 → 493 行。
**本卡停在這裡**：剩下是授權／讀取／核心寫入（不可動），以及 `operation_log`（已參與 acceptance gate，不是獨立 seam）與薄 wrapper 的 recall。
`<400` 若為硬性驗收，需 Owner 裁決並另開窄卡重新定義 journal／operation_log／acceptance gate 邊界；不直接開 S5。
詳見 `.work/handoff/EMEM-RUNTIME-REFACTOR-S4-REVIEW-20261012.md`。

## 結案裁決（2026-10-12，Owner／Mainline）

**正式結案。493 行接受，不開 S5。** 400 行是 Refactor-Mode **觸發門檻**，不是本卡硬性驗收；919 → 493，剩餘部分無乾淨 seam。
400 保留為警示：之後 `runtime.rb` 要新增東西，先判斷是否形成新的真 seam，不得直接繼續塞。

測試債排序（均不屬本卡）：
1. 重放既有查核憑證（`verify_candidate!` 的 replay）：獨立開卡，優先處理——較接近實際治理行為缺口。
2. closeout 非 Hash 的拒絕：低優先，不阻塞產品。
3. 重複的 `authorize!`：defense-in-depth，不為了讓變異變紅硬造工作。

下一步：不再碰 runtime 拆檔，回產品能力主線。
