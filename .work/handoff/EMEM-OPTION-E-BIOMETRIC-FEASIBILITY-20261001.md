# 方案 E（生物辨識簽章）可行性 — RESEARCH_ONLY

```
status   RESEARCH_ONLY（未改動任何產品碼）
opened   2026-10-01
owner    A 線
blocks   A6（Personal Acceptance issuance）→ 連帶 A3／A4／A5（DEFERRED D6）
base     6a3ba78
```

## 0. 結論

**E 不能證明「這個人看過並同意了這一筆」。它只能證明「有人在某個時刻碰了感測器」。**

但它能做到一件有價值的事：**讓關帳無法靜默發生。** 對這個產品真正的威脅
（AI 自己關帳而使用者不知道）來說，那是有效的；對「不可偽造的同意」來說不是。

**建議**：採用 E，但**改名、改定位**——不要叫「Personal Acceptance 的
unforgeable proof」，叫「**關帳需要在場確認**」。並且**不要**用它解鎖
A3／A4／A5 的 receipt resolution，那條仍然 DEFERRED。

## 1. 先撤回我自己講錯的前提

我之前說「Codex 二進位已經含 `credentialId`／`signature`／`publicKey`／
`proof`／`biometricsUnavailable`／`promptHash`，可以沿用它的 Host 生物辨識
流程」。

**在 codex-cli 0.153.2 重現不出來：**

```
二進位  /Users/matt/.codex/packages/standalone/releases/0.153.2-aarch64-apple-darwin/bin/codex

credentialId            0 次
publicKey               0 次
biometricsUnavailable   0 次
promptHash              0 次
otool -L                有 Security.framework，**沒有** LocalAuthentication.framework
```

唯一的 `biometricInfo`／`Biometric Info` 出現在**關於敏感資料分類的政策
文字**裡，不是簽章實作。

所以「沿用 Codex 既有的 Host 生物辨識流程」**這條路不存在**。
E 若要做，是我們自己從 LocalAuthentication／Secure Enclave 做起。

## 2. 查證過的事實

| 事實 | 怎麼查的 |
|---|---|
| 這台機器 Touch ID 可用 | `bioutil -r`：`Effective biometrics for unlock: 1` |
| `LocalAuthentication.framework` 存在 | `/System/Library/Frameworks/` |
| **`localizedReason` 是呼叫端給的** | SDK header `LAContext.h:153`：「**Application** reason for authentication. This string must be provided」 |
| 提示框顯示「app 名稱 ＋ 呼叫端的 reason」 | `LAContext.h:158` 的範例：app 名 `TestApp` ＋ reason `access the hidden records` |
| **任何本機行程都能建立生物辨識綁定的 Secure Enclave 金鑰** | SDK header 有 `kSecAttrTokenIDSecureEnclave`、`kSecAccessControlBiometryCurrentSet`、`kSecAccessControlUserPresence` |

## 3. 為什麼 E 證明不了「同意」

### 3.1 顯示的內容在 AI 可達的那一側

簽章要綁定內容，就得把 candidate 的 hash 放進被簽的 payload。**但決定「提示
框上顯示什麼字」的是呼叫端**（`localizedReason`），而呼叫端是 AI 可達的
（§3.3 已證：AI 與使用者共用 shell）。

所以 AI 可以：

```
以 localizedReason = "確認每週回顧"（看起來很正常）
實際簽的 payload = 它想要的那一筆 candidate
```

使用者看到一個合理的提示、按下指紋，簽出來的是別的東西。
**這就是 confused deputy**，不是同意。

### 3.2 app 名稱分不出 AI 與使用者

提示框的 app 名稱**不是**呼叫端能控制的——它來自程式碼簽章身分。
這點本來有機會成為信任邊界，但**AI 跑的是同一個 binary**，
所以提示框上顯示的名稱完全相同。分不出來。

### 3.3 它證明的是「在場」，不是「知情」

`kSecAccessControlUserPresence` 的語意就是 user presence。
這與 2026-08-30 研究包的結論一致：

> Apple LocalAuthentication 是 OS 管理的使用者認證提示與結果，
> 不會自行證明「此人看過且同意這個 Candidate／action」。

## 4. 那它值得做嗎 —— 要看威脅模型

**這個產品真正的威脅是什麼？** 不是「有人要偽造法庭等級的同意書」，
是「**AI 自己把帳關掉，而我不知道**」。

對那個威脅，E 的效果是真的：

| | 現況 | 有 E |
|---|---|---|
| AI 走 MCP 關帳 | 稽核看得見（4a） | 同左 ＋ 需要實體碰觸 |
| **AI 走 bash 關帳** | **完全隱形**（§3.2 實測） | **需要實體碰觸，會跳提示** |
| 使用者自己關帳 | 正常 | 多按一次指紋 |

**關鍵改善**：那條「AI 用 bash 就隱形」的路徑，E 補得到。
不是因為它不可偽造，是因為**它不可靜默** —— 使用者會看到一個沒預期的提示。

這對單人、單機的個人工具是**相稱的**保護。做到「不可偽造」需要可信顯示
通道（受信任的 UI 渲染被簽的內容），那是 PKI／平台級工程，
屬 `FORBIDDEN_BY_DEFAULT`。

## 5. 建議

**採用 E，但限定定位：**

1. **改名**：不叫「Personal Acceptance unforgeable proof」，
   叫「**關帳在場確認**」（presence confirmation）。
2. **不解鎖** A3／A4／A5。receipt resolution 仍 DEFERRED D6 ——
   E 產生的東西**不是**可解析的 acceptance receipt，不得當成那個用。
3. **如實描述**：產生的證據寫明是 `user_presence_at`，
   **不得**寫成 `informed_consent` 或 `accepted_by_human`。
4. **提示文字要帶可核對的內容**（例如期別與筆數），但**明寫這不構成防護**
   ——它幫使用者發現異常，不能阻止 confused deputy。
5. **保留 D（事後對帳）** 作為搭配：E 讓關帳不靜默，D 讓異常可追。
   兩者都不是機械性阻止，這一點要在卡上講清楚。

## 6. 不建議的做法

- **不要**宣稱 E 讓 Record 變得不可偽造。Record 的 fail closed 來自
  `040196c`（沒有 materializer），與 E 無關。
- **不要**為了讓 A6 看起來「完成」就把 E 的輸出塞進
  `personal_acceptance_ref`。那會讓 evaluator 的 `present?` 檢查通過，
  但內容是 presence 不是 acceptance ——**那正是這整條線一直在修的錯**。
- **不要**自建可信顯示通道。那是平台級工程。

## 7. 要你裁決

| | 問題 |
|---|---|
| **E1** | 採用 E 嗎？（我的建議：採用，但照 §5 限定定位） |
| **E2** | 同意「關帳在場確認」這個定位，而不是「不可偽造的同意」嗎？ |
| **E3** | 同意 **E 不解鎖 A3／A4／A5** 嗎？（它們仍等 receipt issuance 有真實 consumer） |
| **E4** | 要不要同時做 D（事後對帳）？ |

裁決後我開實作卡。**E 的範圍會很小**：一支會跳 Touch ID 的關帳前置檢查，
加上 `user_presence_at` 的證據欄位。不含 PKI、不含可信顯示、不含新 authority。

## 8. 本輪沒有改動產品

```
3a 59/59｜3b 46/46｜3c 485/485
git diff --check 乾淨
```
