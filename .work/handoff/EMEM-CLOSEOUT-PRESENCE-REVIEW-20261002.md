# 關帳在場確認（C1～C7）— 定點 review 交付包

## 鎖定

```
base     9ab4d28   B2 前置接點
review   <本次>
card     CARD-CLOSEOUT-PRESENCE-CONFIRMATION-20261001（OWNER_SIGNED，F1）
```

定點 diff：`git diff 9ab4d28..HEAD`

## 0. 定位（Owner 明訂，程式碼註解逐條寫進去了）

**讓關帳無法靜默完成。不宣稱不可偽造。**

`localizedReason` 是呼叫端給的（研究包 §3），所以呼叫端能顯示合理理由而做
別的事（confused deputy）。證據欄位叫 `user_presence_at`，**不是**
`informed_consent`、**不是** `accepted_by_human`、**不寫**
`personal_acceptance_ref`。**直接竄改 Store 不在宣稱範圍。**

## 1. 交付內容

| | |
|---|---|
| `helper/presence/presence_confirm.swift` | 原始碼（Owner：原始碼與產物一同交付） |
| `vendor/presence/omos-presence-confirm` | **universal binary**（`arm64` ＋ `x86_64`） |
| `vendor/presence/omos-presence-confirm.sha256` | checksum 鎖定 |
| `lib/omos/presence.rb` | 完整性檢查 ＋ 退出碼判定 |
| `Runtime#commit_closeout` | gate 放這裡（最深共用入口） |
| `PAYLOAD_ENTRIES` ＋ `helper` | 安裝只部署既有產物，**不現場編譯** |

helper 的 `--check` 模式**不會跳提示**（給 doctor 與相容性前置檢查用）；
`--confirm` 才會。退出碼是對外契約：`0` 確認、`10` 取消／失敗、
`11` 這台機器不能做生物辨識、`12` 用法錯誤。**未知退出碼一律拒絕。**

不提供密碼 fallback（`localizedFallbackTitle = ""`）——那會讓「在場」退化成
「知道密碼」，而密碼可以寫在腳本裡。

## 2. 驗收

C1～C7 全部落地，共 **+27 條檢查**（3a 71 → 98）。

| | 反證 | 結果 |
|---|---|---|
| R1 | 拿掉 gate | RED |
| R2 | gate 移到寫入之後 | RED |
| R3 | helper checksum 不驗 | RED |
| R6 | conformance 下允許呼叫真的生物辨識 | RED |
| R7 | 證據欄位改名成 `accepted_by_human` | RED |
| — | `guard_helper!` 放行 | RED |
| — | 未知退出碼當成成功 | RED |
| — | `confirm!` 的接線被拆掉 | RED（原始碼層） |

### 2.1 兩個我自己抓到的假綠，請重點複驗

**R4／R5 第一版是假綠**：`confirm!` 在 conformance 下第一行就 raise
（不得呼叫真的生物辨識），所以「helper 缺失放行」與「未知退出碼當成功」
這兩條判定**根本執行不到**。

修法：把判定抽成**純函式** `guard_helper!(problem)` 與
`outcome!(status, err, now:)`，直接測它們。退出碼 `0／10／11／12／139／nil`
逐一驗。

### 2.2 一個我無法觀測的地方，誠實標示

`confirm!` 的**接線**（它真的呼叫了 `guard_helper!`／`outcome!`／
`helper_path`）**只有原始碼層斷言，不是執行驗證** ——
conformance 下執行不到。檢查名稱前面就寫著 `【原始碼層，非執行】`。

真的端到端需要一次實體碰觸，屬 **Owner 手動驗收**（卡 §4 C5）。

## 3. ⚠️ 已接受的驗收條文變成無法驗證，請 Owner 裁決

3c 有四條檢查走 **subprocess MCP 關帳**，現在無法在自動化下執行：

```
session 1 開的週期，session 2 可以接續收尾
第二次 terminal closeout 被拒
跨並行 session 的 retry 換掉 promotion identity 被拒
重啟不產生第二次 terminal closeout
```

原因：關帳要先過在場確認，而 subprocess **無法 in-process 注入 double**，
加環境變數繞過是 Owner 明文禁止的（「不加入降級繞過」）。

**處理方式**：條文**原樣保留、標 N/A**，附明確理由。
**沒有**把它們改寫成現在測得到的那件事 ——
例如「重啟不產生第二次 terminal closeout」原本斷言 `terminal_before == 2`，
我**沒有**把它弱化成「0→0 也算過」，那會讓它在真的壞掉時仍然綠。

**失去的覆蓋**：跨並行 MCP session 的關帳唯一性。
狀態機本身仍有覆蓋（3a 的「closeout 唯一性」，in-process 有注入 double）。

> **要你裁決**：接受這四條轉為 Owner 手動驗收，還是要另開卡想別的辦法？
> 這動到的是**已經 GO 過的週期帳切片**的驗收條文，所以不該由我自己決定。

## 4. 回歸

```text
3a  98/98 PASS｜總檢查 98          （上一版 71/71，本輪 +27）
3b  46/46 PASS｜總檢查 46
3c  481/481 PASS｜總檢查 485，N/A×4
git diff --check 乾淨
真實家目錄：無 ~/.omos（本輪沒有在我的家目錄跳過任何 Touch ID 提示）
```

## 5. 尚未做的事（F1 的其餘部分）

Owner 裁決 F1：**先做好再一起送**。目前完成的是 helper ＋ gate ＋ 驗收。
**還沒做**：

- 新交付包（含 helper 產物）打包與 SHA-256
- `doctor` 加入 `Presence.capable?` 的相容性前置檢查
- INSTALL.md 說明「關帳會跳一次 Touch ID」

**在那些做完之前不得交付給 Lettie／Wen** ——
他們現有的安裝沒有 helper，關帳會被拒（C3 fail closed）。

## 6. 要求

就 §1～§2 給 GO 或 NO_GO，重點在 §2.1（兩個假綠的修法）與 §2.2
（接線只有原始碼層斷言，這個限制是否可接受）。

§3 是 Owner 裁決項，不是 review 項。
