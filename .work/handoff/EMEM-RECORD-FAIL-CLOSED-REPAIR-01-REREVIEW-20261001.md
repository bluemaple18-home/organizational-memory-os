# Record fail closed repair-01 — 定點 re-review 交付包

## 鎖定

```
base       5033b1a   A3/A4 排序發現
review_01  5f8253d   第 1 版（NO_GO，P1×1，immutable）
repair_01  <本次>
worktree   /Users/matt/Documents/ChatGPT/知識庫-emem-a
```

定點 diff：`git diff 5f8253d..HEAD`（2 檔）

## 1. 你的 P1 成立

`write_row_unchecked` 是 public 且沒有 Record guard，外部呼叫端可直接繞過
`write_row` 與 `materialize_record` 寫進偽造 Record。你實測落地成功。

**所以我宣稱的「所有 Record 建立一律 fail closed」是假的。**

根因：我宣稱「**所有** X」時，**從記憶裡列入口，不是從程式碼枚舉**。
我的變異只測了我自己寫的那兩條路（N1 測 `write_row`、N2 測
`materialize_record`、N3 防舊 seam 復活），而 AST allowlist 只檢查
repo 內的呼叫點，擋不住 public API 被外部直接呼叫 —— 你這幾句說得精準。

## 2. 修法：一個承重的 guard ＋ 一條結構性斷言

### 2.1 guard 移到最深的共用入口

```ruby
def write_row_unchecked(kind:, ...)
  materialize_record if kind == "PersonalMemoryRecord"
  authorize!(surface, binding)
  ...
end
```

### 2.2 `write_row` 的 guard **刻意移除**

變異證明它是**冗餘的**：拿掉之後仍然擋得住，因為最深入口還在擋
（本輪變異 N1 轉綠，那是正確行為不是假綠）。

兩個 guard 會讓人以為兩個都承重，而實際上只有深的那個是。
照 `MINIMUM_SUFFICIENT` 砍掉，現在**唯一的 guard 拿掉就是 5 條 FAIL**。

> 你提到可以把 `write_row_unchecked` 改成 private。我沒有改，理由是
> 你自己也說「僅改 visibility 不足以保證 fail closed」——而留著 public
> 讓**直接呼叫的負例測得到**。改成 private 之後那條負例會變成
> `NoMethodError`，測到的是 visibility 而不是 guard。

### 2.3 結構性斷言：枚舉，不是列舉

```ruby
kind_entries = OMOS::Runtime.public_instance_methods(false).select { |m|
  收 kind: 這個 keyword 的
}
每一個都必須以 PMR_RECORD_MATERIALIZATION_UNAVAILABLE 拒絕 Record
```

**第四個入口出現時這條會自動轉紅**，不需要有人記得去補變異。
目前枚舉到 `[:write_row, :write_row_unchecked]`。

這是對本輪根因的直接回應：不再靠「我記得有幾個入口」。

## 3. 反證

| | 變異 | 結果 |
|---|---|---|
| **P1** | 拿掉最深入口的 guard（**你的 bypass**） | **RED** |
| **P2** | **新增第四個入口** `quick_write`（繞過所有既有 guard） | **RED**｜結構性斷言抓到 |
| **P3** | 只擋 `write_row`、放行最深入口（＝上一版的狀態） | **RED** |
| N4 | 錯碼字面值改掉 | RED |
| — | 唯一的 guard 拿掉 | **RED，5 條 FAIL** |

P2 是我自己加的，驗證結構性斷言**真的會抓新入口**，不是只擋我想到的那幾個。

## 4. 回歸

```text
3a  59/59 PASS｜總檢查 59          （上一版 57/57）
3b  46/46 PASS｜總檢查 46
3c  485/485 PASS｜總檢查 485
git diff --check 乾淨
```

## 5. 本輪沒有碰的事

- 沒有建 receipt resolver、沒有宣稱 A3 完成（Owner 裁決）
- 沒有碰 `規格/`、`contract.rb`、`mcp_server.rb`、或任何 B 線檔案
- 沒有新開卡
- 你上一輪已判定可接受的三項（§3 載具改 `MemorySupportLink`、
  Record evaluator 改直接呼叫、§4 措辭如實）本輪**未改動**

## 6. 要求

只定點重審這一個 bypass。重點在 §2.3 的結構性斷言是否足夠 ——
它是為了讓「第四個入口」不必靠人記得。
