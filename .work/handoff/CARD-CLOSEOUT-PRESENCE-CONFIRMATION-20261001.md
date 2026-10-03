# CARD｜關帳在場確認（防止支援路徑靜默關帳）

```
status    DONE（F1 已 GO 2026-10-02；gate 預設關閉，Owner 2026-10-02 裁決正常回顧不依賴指紋）
opened    2026-10-01
owner     A 線
research  EMEM-OPTION-E-BIOMETRIC-FEASIBILITY-20261001（b81657b）
```

## 1. 定位（Owner 明訂，不得擴張）

**這張卡要做的事**：讓**受支援的關帳入口**無法靜默完成 —— 每次關帳都要
一次實體在場確認。

**這張卡不做、也不得宣稱的事**：

| | 不得 |
|---|---|
| ✗ | 宣稱**不可偽造**。研究已證 `localizedReason` 由呼叫端給，AI 可用看起來正常的提示簽別的內容（confused deputy） |
| ✗ | 寫入 `personal_acceptance_ref`。產生的是 **presence**，不是 acceptance；塞進去只會讓 evaluator 的 `present?` 通過，**那正是這條線一直在修的錯** |
| ✗ | 解鎖 A3／A4／A5。它們仍等 receipt issuance 有真實 consumer（DEFERRED D6） |
| ✗ | D（事後對帳）本輪不併做 |
| ✗ | **直接竄改 Store 不在本卡宣稱範圍**（Owner 明訂）。有人直接改 SQLite 檔案，本卡擋不住，也不宣稱擋得住 |

證據欄位一律寫 `user_presence_at`，**不得**寫 `informed_consent` 或
`accepted_by_human`。

## 2. 要解決的實測問題

研究 §3.2 實測過：

```
$ omos-personal-memory review done --period 2026-W39    # AI 用 bash 跑，不經 MCP
COMMITTED urn:omos:personal-memory:review-period:2026-W39
committed_by=["LOCAL_CLI"]
```

**與使用者自己下指令完全相同，稽核分不出來。** 這條路目前完全隱形。

本卡補的不是「不可偽造」，是「**不可靜默**」——使用者會看到一個沒預期的提示。

## 3. 受支援的關帳入口（枚舉，非列舉）

```
cli.rb:336    cmd_closeout            （omos-personal-memory closeout --file）
cli.rb:419    cmd_review_closeout     （omos-personal-memory review done）
mcp_server.rb:238  CloseoutTool       （personal_memory_closeout）
```

**三者全部經過 `Runtime#commit_closeout`** ——那是最深的共用入口，
前置確認放那裡。

> 這是 Record guard 那一輪的教訓：guard 放最深的共用入口，不要在每個
> 公開入口各放一個（會讓人以為每個都承重，而實際只有深的那個是）。

## 4. 驗收

| | 條件 | 預期 |
|---|---|---|
| **C1** | 前置確認成功 | 關帳完成，證據含 `user_presence_at` |
| **C2** | 前置確認失敗／使用者取消 | 拒絕，`PMR_PRESENCE_NOT_CONFIRMED`，**關帳不落地** |
| **C3** | helper 不存在／無法執行 | **拒絕**（fail closed），`PMR_PRESENCE_HELPER_UNAVAILABLE`。不得靜默放行 |
| **C4** | **枚舉**：每一個會 commit closeout 的 public Runtime 入口都經過前置確認 | 新增第四個入口時自動轉紅 |
| **C5** | 三個受支援入口（兩個 CLI ＋ 一個 MCP）各自實測都經過前置確認 | 逐條 |
| **C6** | 產品碼**不得**注入前置確認的 double | 原始碼層斷言。測試注入 double 必須在測試原始碼裡看得見 |
| **C7** | 證據欄位名鎖定 `user_presence_at`，且**不得**出現 `personal_acceptance_ref` | 字面值斷言 |

每條要有轉紅的隔離變異。**變異必須真的觀測到被保護的那件事。**

**conformance 不得呼叫真的生物辨識** —— 比照 `Schedule.launchctl` 的既有
形狀（機器強制，不靠人遵守）。測試用明確注入的 double，不靠環境變數繞過。

## 5. 兩個實作前提，請先看

### 5.1 需要一個編譯過的 helper

macOS 沒有現成會跳 Touch ID 的系統二進位（`bioutil` 只有設定、`security`
沒有生物辨識提示 API）。要叫出提示必須透過 LocalAuthentication／
Secure Enclave，也就是一支編譯過的小程式。

**這不是新的約束類別**：交付包本來就帶 native extension（sqlite3），
installer 本來就有 `strip_quarantine!`，INSTALL.md 本來就有
`xattr -dr com.apple.quarantine`。預編譯的 helper 走同一條路。

但要注意：`swiftc` 只在**有 Xcode CLT 的機器**上才有（我這台有，
Lettie／Wen 大概沒有）。所以 helper **必須預先編譯進交付包**，
不能在安裝時編。

### 5.2 fail closed 會讓既有安裝暫時關不了帳

C3 要求 helper 不存在時**拒絕**。所以在新交付包送出去之前，
Lettie 與 Wen 現有的安裝**關帳會開始被拒**。

**兩個選擇，請裁決**：

| | 做法 |
|---|---|
| **F1** | **先做好再一起送**（建議）。本卡實作完、連同新交付包一起更新，中間不中斷 |
| **F2** | 先合進主線，接受他們短期關不了帳，另外通知 |

我建議 F1 —— 關帳是每週要用的功能，不該為了一個尚未送出的保護而中斷。

## 6. 不在範圍

- 可信顯示通道（受信任的 UI 渲染被簽的內容）。那是平台級工程，
  屬 `FORBIDDEN_BY_DEFAULT`
- PKI、憑證鏈、attestation
- 直接竄改 Store（Owner 明訂不在宣稱範圍）
- D 事後對帳
