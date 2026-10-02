# F1 repair-02 — 定點 re-review 交付包

## 鎖定

```
base       4c3c2e9   B2 接點 repair-01（已 GO）
review_01  78a7ff3   F1 第 1 版（NO_GO，immutable）
repair_01  6673c73   P1-1／P1-2 已修（你已確認）
repair_02  <本次>
```

定點 diff：`git diff 6673c73..HEAD`（1 檔：`test/conformance_3c.rb`）

## 1. 你的 P1 成立

`presence_capability` 我只從 **standalone doctor** 的「無 FAIL」斷言排除，
**沒有涵蓋 setup 那兩條**。setup 最後會跑 doctor，能力不足時 doctor 回 FAIL
→ setup exit 1 → 你的環境 485/487。

**修法照你的建議**：setup 的成功路徑從**帶 `TEST_STUB` 的測試 artifact** 跑。

**沒有把 production 的 capability FAIL 弱化成成功。** 那個語意保留著 ——
不能做生物辨識的機器關不了帳，doctor 照實報 FAIL、setup 照實 exit 1。
換掉的是**測試用的 artifact**，讓成功路徑有固定的能力。

## 2. 驗證：我模擬了你的環境

把 repo 的 helper 暫時換成「`--identify` 回 `PRODUCTION`、`--check` 回
exit 11」的 stub，重現「這台機器不能做生物辨識」：

```
./vendor/presence/omos-presence-confirm --check
PRESENCE_UNAVAILABLE: simulated
exit=11
```

結果：

```
3c conformance：487/487 PASS｜總檢查 487     ← 修好了
3a conformance：109/110                      ← 見下
```

3a 少的那一條是 `預編譯 helper 同時支援 arm64 與 x86_64` —— 因為我模擬用的是
shell script 不是 Mach-O。**那正是交付斷言該做的事**，不是缺陷。

正式 helper 已還原並逐位元組確認：
`38c328ebac2bf8ea1b6337a717c51f744e3ac9c5eef8e527e728451d4a222803`

## 3. 新的交付包

```
路徑      /private/tmp/claude-501/-Users-matt/0c04bd40-539a-47e9-8db3-331a48bd132d/scratchpad/OMOS-Personal-Memory.zip
SHA-256   f0814cec49dab1f44eb0459c8cc17346e535003c79ee2c8d978016e2a3434f3a
```

> **上一輪那個 `213b6502…` 已作廢。**

### 一件要講清楚的事：ZIP 的 SHA 不可重現

`ditto` 產生的 ZIP **內嵌時間戳**，所以即使內容完全相同，重打包也會得到
不同的 SHA。

**所以「claimed SHA」只能綁定到那個確切的檔案，不能靠重打包來驗。**
內容一致性改用兩個可重現的證據：

```
包內 helper SHA   38c328ebac2bf8ea1b6337a717c51f744e3ac9c5eef8e527e728451d4a222803
樹上 helper SHA   38c328ebac2bf8ea1b6337a717c51f744e3ac9c5eef8e527e728451d4a222803  （相同）
presence.rb       與工作樹逐位元組一致
doctor.rb         與工作樹逐位元組一致
```

從這個 ZIP 解出來跑 doctor（沙箱 HOME）：

```
OK   presence_helper       PRODUCTION／x86_64+arm64
OK   presence_capability   這台機器可以做生物辨識，關帳會跳一次確認
```

**尚未交付給任何人。**

## 4. 回歸

```text
3a  110/110 PASS｜總檢查 110
3b  46/46   PASS｜總檢查 46
3c  487/487 PASS｜總檢查 487
3c  487/487（模擬無生物辨識能力的環境）     ← 本輪新增的可重現性證據
git diff --check 乾淨
真實家目錄：無 ~/.omos；本輪沒有跳過任何 Touch ID 提示
```

## 5. 要求

只定點重跑 3c，並確認你的環境也是 487/487。

本輪只改了 `test/conformance_3c.rb`，**沒有碰產品碼**、B4、A3／A4／A5、
`規格/`、或 B 線檔案。
