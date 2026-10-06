# repair-03 複審交付包｜Gate 9 與「清單不等於完整」

```
base       9e187b1
review     36f0c07
card       .work/CARD-PERSONAL-CORRECTION-20261006.md
輪次        第 3 輪 NO_GO → repair-03
```

## 0. 結論

**Gate 9 修掉了。但更重要的是：你那句話讓我發現我的修法形狀一直是錯的。**

> 八條清單的固定數量只能證明八條沒少，不能證明 gate inventory 完整

**你是對的，而且那正是我補三次還漏第四條的原因。**

## 1. 我一直在做錯的事

```
第 1 輪 P1-1   subject 綁定         → 我補了一條判斷
第 1 輪 P1-2   store 的唯一性       → 我補了一條判斷
第 2 輪 P1     原子落地＋精確重放   → 我補了兩條判斷
第 3 輪 P1     完整解析             → 若再補一條判斷，第五條還是會漏
```

四次的共同原因不是「我不夠仔細」，是**我寫了平行實作**：

```
升格側   verification_row!      → 呼叫 Verification.receipt_problem（完整）
更正側   correction_verification! → 自己比 subject 與字面 PASS（部分）
```

只要兩條路徑各有一份判定，**升格那邊加的任何新 gate 都不會自動套到更正**。
清單再長也追不上，因為清單是人維護的。

## 2. 修法：讓那條路呼叫同一支

`correction_verification!` 現在只剩三件事：

```ruby
row = rows.find { ... }                                   # 找到列
problem = Verification.receipt_problem(row[:resource],    # 交給共用 parser
                                       candidate: subject)
unless row[:resource]["verification_status"] == must_be   # 再判 gate 的 PASS
```

`subject` 是把 proposal 映成 parser 要的身分形狀（parser 以 `candidate_id`
認 subject，更正的 subject 就是提案本身）。

**於是 checks 與 status 的一致性、subject、tenant／owner、基本形狀一次到位；
以後 parser 加什麼，更正自動跟著有。**

## 3. 反例與反驗

```
直接 SQL 插一張持久化的偽造 receipt：
  subject 對、verification_status=PASS、checks 卻是 FAIL、
  tenant／owner 錯、issued_by=CALLER_FORGED

修前  correction_question ✅ 成功、ACCEPTANCE_REQUESTED +1、apply ✅ 成功、
      supersession=1
修後  ✅ PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT
      （訊息帶 parser 的原因：status 與 checks 推導不一致）
```

**產品不得信任持久化的列** —— 那一列可能是舊版本或直接存取寫進去的。

## 4. 我也更正了 `gate_parity` 自己的錯誤宣稱

原本「清單長度寫死」的註解暗示數量等於完整。現在明寫：

```
① 這個數字只保證**已知的這幾條沒少**，不保證沒有第十一條
② 真正讓 parity 結構成立的不是清單，是**兩條路徑共用同一份實作**
```

並加一條 tripwire 盯「更正那側有沒有呼叫共用 parser」，
**而且在註解裡說明它是 tripwire 不是證明**：
它擋得住「有人又去寫第二份判定」，擋不住「共用的那份本身不夠」——
後者只能靠行為斷言。

## 5. 新測試

```
Gate 9   兩條路徑都用「繞過產品直接寫進 store」的偽造 receipt 驗
         更正側並檢查拒絕後三種副作用皆為 0
         （ACCEPTANCE_REQUESTED／AcceptanceReceipt／MemorySupersessionReceipt）
         apply 直接走也要被擋（不能只有 question 擋）
Gate 10  只改 tenant、checks 仍一致 → 也要擋
         （否則 Gate 9 只測到 checks 那一半）
```

每個 forge 都帶前置條件：**parser 自己必須認為那張有問題**，
否則這條測不到「有沒有解析」。

三個變異各自轉紅：退回只比 subject 與字面 PASS／parser 不比 checks 一致性／
parser 不比 tenant 與 owner。

## 6. 我還沒做到的事（請據此判斷能不能收）

**只有這一個 gate 改成共用實作，其餘仍是平行的。** 具體而言：

```
已共用   VerificationReceipt 的解析（本輪）
仍平行   「必須問過」的判定（acceptance_request! 兩邊各自呼叫）
仍平行   consent 的判定（Acceptance.problem 兩邊各自呼叫，但 subject 形狀不同）
仍平行   原子落地（兩邊各自組 prepared 陣列）
仍平行   精確重放（兩邊各自判，而且判法不同——升格比 row 存在、更正比 id）
```

這四處目前**行為上都已被 gate_parity 的行為斷言覆蓋**，但它們仍是兩份程式。
**要真正封口，應該把「需要使用者同意才生效」這件事抽成一條共用流程，兩個
路徑只提供差異（subject kind、要落地哪幾列）。** 那是一張重構卡，不是這張卡
該塞進去的——但在它完成之前，我不宣稱 parity 已封口。

## 7. 回歸

```
3a 164/164   3b 87/87   3c 508/508   upstream 5/5
三個 validator PASS   drift 9 files PASS
g6 32+6   verification_seam 10   promotion_to_record 15
promotion_repair_01 12   recall_bounded 36   mcp_tool_calls 16
correction 22   gate_parity 12
```

## 8. 請你回答

```
Q1  §6 的四處「仍平行」裡，有哪一處現在就有可利用的缺口？
Q2  §4 的 tripwire 寫法可接受嗎，還是你認為它仍在過度宣稱？
Q3  Gate 9 的反例還有哪個欄位組合是我沒試的？
Q4  §6 的共用流程重構，你認為該在收這張卡之前做，還是另開卡？
```
