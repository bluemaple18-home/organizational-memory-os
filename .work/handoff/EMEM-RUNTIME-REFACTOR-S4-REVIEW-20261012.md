# runtime.rb 重構 S4（closeout 切片）review 交付包

**結論：關帳（closeout）搬進 `runtime/closeout_slice.rb`，行為不變。請 review。**
`runtime.rb` 573 → 493 行。

## 搬了什麼

原 `runtime.rb` 419–499 行，逐字搬移、僅縮排 +2（用 diff 對 `HEAD`＝`e953bbd` 驗證，零差異）：
`attr_writer :presence`、`def presence`、`commit_closeout`（含其說明註解）。
`CLOSEOUT_REJECTED` 常數留在 `runtime.rb` 本體（`operation_log` 也用它）。
`runtime.rb` 只多兩行：`require_relative` 與 `include CloseoutSlice`。
3a 的切片下限斷言順手加上 `closeout_slice.rb`。

## 證據

- **單點變異，透過原入口**（改前 diff 確認有套上，改後還原並確認）：
  - A 拿掉「對答不完整就拒絕」→ `conformance_3a` **156/167（RED）**
  - B 拿掉「週期契約不過就拒絕」→ `conformance_3a`、`conformance_3c` **直接報錯中斷（RED）**
  - C 拿掉「closeout 不是 Hash 就拒絕」→ **全部存活**（見下）
- **原始碼斷言不變盲**：驗收 C6（presence 不得由產品碼注入）讀的是 `RUNTIME_FILES` glob，已涵蓋新切片；3a 仍 167/167。
- **回歸**（Ruby 3.4.10／Bundler）：3a 167／3b 87／3c 508／upstream 5；verification_seam 10；promotion_repair_01 12；
  mcp_tool_calls 16；correction 22；gate_parity 12；governance_derivation 6；g6_review_entry 6；g6_skill_registration 32；
  drift gate 9 files byte-identical；runtime_contract validator PASS；`git diff --check` PASS。

## 回歸裡「不是綠」的項目（與 S3 相同，非本片造成）

`promotion_to_record` 2 failures、`recall_bounded` 1 failure、`validate_personal_memory_resource_contract` FAIL、
`surface_coverage` 卡住。S3 review 已在父版重現前三項；本片沒有重新調查根因。

## 變異沒抓到的（只記錄，沒動）

C：拿掉 `commit_closeout` 開頭的 `raise Rejected, "PMR_CLOSEOUT_NOT_MAP" unless closeout.is_a?(Hash)`，
3a／3c／mcp_tool_calls 全綠。逐字搬移，所以是**搬移前就存在的覆蓋缺口**。要補另開卡。

## 還沒做的

`runtime.rb` 仍 493 行（門檻 400）。按 S3 裁決：本片 GO 後重新量測，再判斷 `operation_log`
是否已形成真正的「證據投影」seam；授權／讀取／核心寫入維持原位，不為行數硬拆。

## 裁決（2026-10-12，外部 review）

**GO，S4 收尾。** 無新的 P0／P1／P2。`e953bbd..0c7eebf` `git diff --check` PASS；`commit_closeout`／`presence` 逐字等價，
仍是 Runtime public method（owner 變 `CloseoutSlice`）；3a 167/167；`runtime.rb` 573 → 493。
「拿掉 closeout 必須是 Hash」抓不到＝既有覆蓋缺口，不阻擋。

**不做 S5（拆 operation_log）。** `operation_log` 不只是證據顯示：`AcceptanceSlice#acceptance_request!`
（`acceptance_slice.rb` 約 64 行）直接讀它來確認問句真的送出過，已參與 acceptance gate，當獨立 evidence projection 搬走邊界是假的。
且只約 30 行，搬完仍約 460 行；recall wrapper 約 20 行。為湊 <400 硬拆違反母卡「依真 seam 拆」。
**這張等價搬移重構卡停在 493 行。** 若 <400 是硬性驗收，另開一張窄卡先重新定義 journal／operation_log／acceptance gate 的邊界，再決定怎麼拆。
