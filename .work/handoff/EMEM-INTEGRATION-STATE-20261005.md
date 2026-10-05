# 整合狀態（Mainline：CC，Owner 於 2026-10-05 指派）

```
main      44a1fba
package   ~/OMOS-Personal-Memory-a8ba07d.zip
          SHA-256 810a265d5fced539e7ab1a569dfc6bc778854f9699e1351090586d9bc4bc1164
date      2026-10-05
```

## 1. 分支整合：**已清乾淨**

| worktree | HEAD | 狀態 |
|---|---|---|
| `知識庫`（main） | `44a1fba` | — |
| `emem-ab-integration` | `a8ba07d` | ✅ 已在 main |
| `知識庫-emem-b` | `b3f64f2` | ✅ 已在 main |
| `知識庫-emem-a` | `f088c7e` | ✅ **本輪補合** |
| `知識庫-taskref` | `90594df` | ⬜ **刻意不合併**（該 branch 自己的 commit 寫明「本 branch 維持不合併」，後繼 closeout 已 ACCEPTED_GO `6bfacff`） |

### 本輪補合的缺口

`知識庫-emem-a` 有兩個 commit 一直沒進 main，造成**main 上看不到整合候選與
真人驗收是怎麼被複核的**：

```
745c4de  CC 獨立 review A／B 整合候選 c1e32e3——GO
f088c7e  CC 獨立複核 G6 真人同-session 驗收——證據與結論一致
```

純 `.work` 文件，未碰 `product/`／`scripts/`／`規格/`。已於 `44a1fba` 合入。

**Owner 的 17 項未提交內容全程未動**（16 untracked ＋ `CLAUDE.md`）。

## 2. ⚠️ 家目錄有兩包，舊的那包是危險的

```
~/OMOS-Personal-Memory-a8ba07d.zip   10月 5   810a265d…   ← 本輪，完整
~/OMOS-Personal-Memory.zip           10月 2   f0814cec…   ← **舊，缺三個能力**
```

舊包實測內容：

| | 舊包 | 新包 |
|---|---|---|
| G1 的 `--interview`（關帳要對答） | **0** | 4 |
| G6-b 的原生 skill 註冊 | **0** | 5 |
| G6-a 的 resume 恢復指引 | **0** | 1 |
| `skills/weekly-review/SKILL.md` | **無** | 有 |

**舊包交出去的話，AI 根本不會開口問，skill 也不會被 Host 看到** ——
那正是 G6 要驗的兩件事。

**我沒有覆蓋或刪除它**（家目錄的檔案）。要 Owner 決定：

| | 做法 |
|---|---|
| **P1（建議）** | 刪掉 `~/OMOS-Personal-Memory.zip`，只留帶 commit 戳的新包 |
| P2 | 改名成 `OMOS-Personal-Memory.obsolete-20261002.zip` 保留 |
| P3 | 用新包覆蓋 `~/OMOS-Personal-Memory.zip`（維持固定檔名） |

## 3. 能力鏈的位置

```
1 存入        ✅ 交付
2 每週回顧     ✅ 交付，且 2026-10-04 有真人實證（AI 真的開口問、答案有保存）
3 週期帳       ✅ 交付（G1／L4：未對答不得關帳，拒絕會留痕）
4 回報        ✅ 交付
5 召回        ⬜ 契約 SSP-292 已 ACCEPTED_GO，**未開實作卡**
6 升格        ⬜ 契約 SSP-294 已 ACCEPTED_GO，**未開實作卡**
7 更正／取代   ⬜ 契約 SSP-293 已 ACCEPTED_GO，**未開實作卡**
```

**9/18 到今天的所有工作都在 1–4 格上加固。** 5–7 格的契約在 9 月初就簽了，
從來沒有被切成實作卡 —— 這是整條鏈最大的缺口，不是任何單一 bug。

## 4. 現行未結項目

| 項目 | 狀態 |
|---|---|
| `claude -c` 原生支援 | 未做。目前是**有出口的拒絕**（給 `--resume` 指令），已驗證可恢復 |
| `CARD-VISIBILITY-FIELD-SEMANTICS-CLEANUP` | OPEN。契約裡兩套詞彙未對齊，三個選項待 Owner 裁決；`inbox.rb` 屬 B 線 |
| `CARD-B4-COMPARISON-SEAMS` | DEFERRED（Owner H1） |
| `CARD-PERSONAL-READ-AUTHORITY-DEFERRED` | DEFERRED（有觸發條件，非取消） |
| `CARD-PERSONAL-READ-BOUNDED-PROJECTION` | OWNER_SIGNED，R1～R6 可實作 |
| `~/.omos` 殘留空 DB | 依 Owner 指示保留。內容：建表 ＋ 一筆 `STORE_READ`，無任何記憶 |
| 推送 | 未推送，main 只在本機 |
| 正式安裝 | 未安裝，全程沙箱 |

## 5. Mainline 裁決：下一步做 5–7 格

**不是** 繼續打磨 1–4 格，**不是** 先清詞彙那張卡（非阻塞）。

理由：使用者會不會覺得「這個記憶有用」，取決於**召回**（5）。
存得進去但叫不出來，前四格的價值無法兌現。

切卡順序（待 Owner 確認後我再開卡）：

```
1. 召回（SSP-292 MemoryContextPack）—— 最小足夠：能在 session 裡叫出相關記憶
2. 更正／取代（SSP-293）—— 記錯了要能改，否則召回會放大錯誤
3. 升格（SSP-294）—— 牽涉組織邊界與 promotion gate，最後做
```

**我不打算一次開三張。** 先開召回，驗到真人能用，再決定下一張。
