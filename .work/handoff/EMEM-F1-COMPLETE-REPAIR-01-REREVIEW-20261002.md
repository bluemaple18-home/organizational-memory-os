# F1 repair-01 — 定點 re-review 交付包

## 鎖定

```
base       4c3c2e9   B2 接點 repair-01（已 GO）
review_01  78a7ff3   F1 第 1 版（NO_GO，P1×2，immutable）
repair_01  <本次>
worktree   /Users/matt/Documents/ChatGPT/知識庫-emem-a
```

定點 diff：`git diff 78a7ff3..HEAD`

## 1. P1-1 production 接受 TEST_STUB — 成立

我的 guard 只在 `OMOS_CONFORMANCE` 存在時驗 identity，所以只證明了一半：

```
conformance 不會誤用正式 helper   ← 成立
production 不會誤用測試 stub      ← **不成立**
```

你重現的情況（unset `OMOS_CONFORMANCE` ＋ 自稱 `TEST_STUB` ＋ checksum 合法
→ `confirm!` 回時間 exit 0）**等於把 gate 關掉**。

**修法**：`guard_identity!(identity, conformance:)` **無條件**驗，兩個方向都擋。

```
conformance → 只收 TEST_STUB
production  → 只收 PRODUCTION
其他值／--identify 失敗 → PMR_PRESENCE_HELPER_UNAVAILABLE
```

### 驗證（8 格矩陣全部落地）

| identity | production | conformance |
|---|---|---|
| `PRODUCTION` | ok | reject |
| `TEST_STUB` | **reject** | ok |
| `BOGUS` | reject | reject |
| `nil` | reject | reject |

### 你指定的端到端反證

拿測試 artifact、**移除 `OMOS_CONFORMANCE`**，用 subprocess 跑：

```
端到端：production（無 OMOS_CONFORMANCE）拿測試 stub 必須被拒  → PMR_PRESENCE_HELPER_UNAVAILABLE
端到端：conformance 拿測試 stub 可以通過（對照組）              → ACCEPTED
```

> 寫這條時我自己踩了一個坑，記下來：**從 env hash 刪掉 key 不會 unset**，
> 子行程會繼承父行程的值（Open3 預設合併）。第一版因此「production 探針」
> 其實帶著 `OMOS_CONFORMANCE` 在跑，assertion 假綠。要 unset 必須**保留
> key 並設成 `nil`**。

### 變異

| | 變異 | 結果 |
|---|---|---|
| 退回「只在 conformance 下驗」（＝第 1 版） | RED |
| `guard_identity!` 直接 return | RED |
| `expected = identity`（永遠相符） | RED |

## 2. P1-2 交付物無法綁定 claimed SHA — 成立，而且原因是我的操作錯誤

你說那個 handoff 檔不存在 —— **它真的不存在**。

原因：我把 `git diff --check && cat > handoff <<'MD' …` 串在一起，而
`git diff --check` 當時因為一個行尾空白**失敗**，所以 `&&` 後面的 heredoc
**根本沒執行**。我卻在回報裡當它存在，還引用了它的路徑。

**桌面那個 ZIP 不是本輪的包**，你驗的 `2e7f883…` 是 2026-10-01 的舊包，
裡面沒有 presence helper。**那個不能送。**

### 本輪的包（確切路徑）

```
路徑      /private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/OMOS-Personal-Memory.zip
SHA-256   213b65029a9d53070a946d0b5392070d23d7d3cf2c71c1d13d222a9d6c86e467
大小      10 MB
```

從**這個 ZIP 實際解出來**跑過（沙箱 HOME）：

```
lipo -archs   x86_64 arm64
--identify    PRODUCTION
doctor        OK  presence_helper      PRODUCTION／x86_64+arm64
              OK  presence_capability  這台機器可以做生物辨識，關帳會跳一次確認
```

> **尚未交付給任何人。**

## 3. 順帶修掉你指出的不可重現（3c 482/486）

你的環境正式 helper `--check` 回 exit 11，所以 `presence_capability` 報 FAIL。
那是**正確的產品行為**（不能做生物辨識的機器關不了帳，使用者要知道），
但會讓「doctor 無 FAIL」在不同機器上給不同結果。

**兩處處理：**

1. `Doctor#presence_checks` 原本用全域 `Contract::ARTIFACT_ROOT`，**忽略它
   自己的 `product_root`** —— 那本身是設計不一致。改成檢查它被告知的那個
   artifact（`Presence.helper_path_in(root)` 等）。in-process 的 doctor 測試
   因此可以指向帶 stub 的副本。
2. workspace B 的 subprocess doctor **不動 artifact**（塞 stub 會改掉內容、
   讓 artifact identity 重算的檢查轉紅）。改用 `codex_cli_identity` 的既成
   做法：把環境相依那一項排除在「無 FAIL」清單外，另外單獨驗它
   「只會是 OK 或 FAIL，而且兩種都照實說」。

**所以你的環境現在也該是 487/487。** 請確認。

## 4. 回歸

```text
3a  110/110 PASS｜總檢查 110
3b  46/46   PASS｜總檢查 46
3c  487/487 PASS｜總檢查 487
git diff --check 乾淨（這次確認過）
真實家目錄：無 ~/.omos；本輪沒有跳過任何 Touch ID 提示
```

## 5. 要求

只定點重審這兩個 P1 ＋ §3 的可重現性。

**GO 之後**才做：交付新 ZIP、Owner 在真機跑一次 `review done` 確認真的跳
Touch ID（端到端那一面自動化只到原始碼層）。

本輪**沒有**碰 B4、A3／A4／A5、`規格/`、或 B 線的檔案。
