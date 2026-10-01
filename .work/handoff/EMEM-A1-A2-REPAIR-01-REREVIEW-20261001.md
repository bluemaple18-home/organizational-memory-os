# A 線 A1／A2 repair-01 — 定點 re-review 交付包

## 鎖定

```
base              e85b0fb   控制基準
original_review   00e331e   A1/A2 第 1 版（NO_GO，P1×2，immutable）
delivery_1        e010215   第 1 版交付包（immutable）
repair_01         70c155a   本次修復
branch            cc/emem-a-write-authority
worktree          /Users/matt/Documents/ChatGPT/知識庫-emem-a
```

定點 diff：`git diff 00e331e..70c155a`

`traces_to`：一次 batch confirmation，但底層 Candidate acceptance 可追溯。

## 1. P1-1 — 唯一 writer 斷言整檔豁免

**你的 finding 成立。** 前一版把整個 `runtime.rb` 排除，所以在該檔新增第二個
public method 呼叫 `write_row_unchecked` 時，斷言仍是 `[]`、3a 仍全綠，
但 Record 實際寫得進去。

改成 **method 級 allowlist**：逐行追蹤目前在哪個 `def` 裡，只有
`write_row`／`write_row_via` 可以呼叫 `write_row_unchecked`；
`materializer.rb` 整檔允許（它還不存在，先留位）。

```ruby
ALLOWED_UNCHECKED_CALLERS = {
  "omos/runtime.rb"      => %w[write_row write_row_via],
  "omos/materializer.rb" => :any
}
```

**反證（用你的手法）**：在 `runtime.rb` 加

```ruby
def convenient_record_write(resource:, idempotency_key:, surface:)
  write_row_unchecked(kind: "PersonalMemoryRecord", …)
end
```

→ **RED**，而且訊息直接指出
`omos/runtime.rb:104（在 convenient_record_write 裡）`。

## 2. P1-2 — 偽造 receipt fixture 仍是成功基底

**你的 finding 成立。** 改成任意字串仍全綠、Record 仍落地。

**移除 permissive 預設**：`record_body` 改為**必填**

```ruby
def record_body(record_id, link_ref, verification_receipt:, acceptance_receipt:)
```

並提供 `FORGED_VERIFICATION_RECEIPT` / `FORGED_ACCEPTANCE_RECEIPT` 常數，
讓呼叫端**明確宣告自己用的是偽造的**。12 處呼叫點全部改掉。

另新增兩條，把「偽造目前會成功」這件事從**靜悄悄的綠**變成**明確標記的缺口**：

```
【已知缺口 A3 未完成】偽造 receipt 目前仍被接受（evaluator 只做 present?）
支撐上一條的事實：evaluator 對 receipt 只做 present? 不解析（恰 4 處）
```

**A3 落地後第一條必須翻面成「被拒」。** 第二條是它的事實依據，
`present?` 的呼叫數從 4 變動時會轉紅。

> ⚠️ **本次改了 `record_body` 的簽名。**
> **checkpoint-1 仍未到達**，B 線整合前要重新對基準。

## 3. §2.1 措辭 — 你判 NO_GO，已改

`runtime.rb` 原本寫「只有 materializer 能走」與「Record 一律 fail closed」，
與 `write_row_via` 可直接呼叫的事實矛盾。現在改成：

> 這不是「只有 materializer 能走」——任何呼叫端都能自己填
> `via: MATERIALIZER_VIA`。原始碼層的 method 級斷言守的是
> 「產品碼裡不得出現第三個呼叫點」，**不是執行期的阻擋**。
>
> **現況**：Record **還不是不可偽造的**。A3／A4 完成後才談得上 fail closed。

## 4. 你指出的證據不可重現 — 根因與修法

**這是本輪最有價值的 finding**，而且它不在我的 diff 裡。

`3c` 在有 codex 的機器是 484/484、沒有的是 481/482，兩個根因：

1. `codex_cli_identity` 依**執行者 PATH 上有沒有 codex** 在 OK／WARN 間跳動，
   而它被鎖進了 WARN 白名單。
2. 有一段真 Host 驗證只在有 codex 時才跑；其中一條在沒有 codex 時
   **報 PASS 而 detail 寫「略過」**——那是把驗不到的東西報成通過，
   正是本產品一路在防的假成功。

修法：

- `codex_cli_identity` 移出環境相依的白名單，另外驗「它只會是 OK 或 WARN」。
- 無 codex 時三條改報 **N/A**（含那條假成功）。
- report 行加上**總檢查數**。

```
有 codex：3c 485/485 PASS｜總檢查 485
無 codex：3c 482/482 PASS｜總檢查 485（3 項本環境無法驗證，見上方 N/A）
```

> **總檢查 485 跨環境固定**，差別出現在 N/A 那一行，不是出現在 `x/x` 上。
> 交付證據請以「總檢查數」為準。

這是同一個根因第四次（測試讀 process 級狀態逃出沙箱）——
前三次是 xattr 讀真實 HOME、setup 測試用真 launchd、為反證 guard 而關掉 guard。

## 5. 回歸

```text
3a  32/32 PASS｜總檢查 32
3b  46/46 PASS｜總檢查 46
3c  485/485（有 codex）／482/482｜總檢查 485（無 codex）
git diff --check 乾淨
```

**3a 的演進**：26/26（原始，含偽造正例）→ 30/30（A1/A2）→ 32/32（repair-01）。
**覆蓋一路增加，沒有下降。**

## 6. 仍未完成（請確認這個中間狀態現在可不可接受）

- **A3 之前 Record 仍可被偽造。** 本輪只是止血，已以
  `【已知缺口 A3 未完成】` 明確記錄，不再靜悄悄地綠。
- **checkpoint-1 仍未到達**（`record_body` 簽名這次又改了）。
- 本輪**沒有**碰 `contract.rb`、`規格/`、或任何 B 線檔案。

## 7. 要求

就 §1～§4 給 GO 或 NO_GO。每條 P0/P1 附可重現的變異。

特別請確認 **§4 的修法是否足夠** —— 「總檢查數」這個不變量能不能真的讓
後續交付證據可重現，還是有別的環境相依我沒找到。
