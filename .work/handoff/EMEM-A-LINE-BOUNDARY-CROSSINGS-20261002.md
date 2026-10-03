# A 線越界清單 ＋ G6 歸屬 — 交 B 線與 Owner

```
status   待 Owner 裁決（G6 歸屬）＋ 交 B 線知悉（越界清單）
opened   2026-10-02
base     e85b0fb（兩線切分的起點）
head     9ffd683
```

## 0. 為什麼有這份文件

切分文件 §3.1 列了「**只有 B 能改**」的檔案。我在 A 線這十幾輪**改了其中六個**。

**Codex 每輪 rebase 都接得下去，所以沒出事 —— 但那是運氣，不是流程。**
我該主動報，而不是等被發現。

同時 G6（「hook 產出提示 → AI 真的開口」未被觀測）的修復面落在 B 的所有權
檔案上，所以歸屬要先定，否則 Owner 的真機驗收一出結果就會卡。

## 1. 越界清單（從 git 撈出來的，不是憑記憶）

`git diff e85b0fb..9ffd683`，涉及 **12 個 commit**：

| 檔案 | 變動 | 改了什麼 | 切分文件有授權嗎 |
|---|---|---|---|
| `mcp_server.rb` | +37 −5 | `read_rows_projected` 接線、`identity`／`load_identity!`、`refuse_no_identity`、ReadTool 回內容 | ✅ **有** —— §4.5「A 提供 B1 的授權讀取 seam」 |
| `inbox.rb` | +22 −4 | 抽出 `import_source` 共用核心、`authorize_capture!` 前置、binding 傳遞 | ✅ **有** —— §4.6「或 A 同意後抽出的共用入口」 |
| `cli.rb` | +62 −12 | `--interview` 選項、`read_interview`、`with_runtime(path, opts)`、`review history` 的對答／被拒輸出、receipt 的 `rejected_attempts` | ❌ **沒有** |
| `review_ledger.rb` | +40 −7 | `build_done`／`build_skip` 收 `interview:`、`rejected_count`、`receipt_state` 與 `history` 的新欄位 | ❌ **沒有** |
| `conformance_3b.rb` | +7 −4 | `MCPClient` 的 `home:` 必填所需的呼叫端修正 | ⚠️ **連帶** —— 由我在 `support.rb` 的簽名變更造成 |
| `conformance_3c.rb` | +203 −35 | 沙箱 HOME 修正、closeout fixture 帶 interview、setup 改用帶 stub 的 artifact、四條 N/A 恢復、receipt 欄位集合擴充 | ⚠️ **連帶** —— 多數由我的 A 線變更逼出來 |
| `review_queue.rb` | 未動 | — | — |
| `skills/` | **未動** | — | — |

**沒有授權的是 `cli.rb` 與 `review_ledger.rb`。** 那兩個是 E（在場確認）、
F1（doctor）、G1（對答內容）做出來的 —— 那幾張卡 Owner 都核准了範圍，
但**沒有人裁決過「A 可以改 B 的檔案」**。

## 2. 目前沒有造成衝突的證據

| | |
|---|---|
| B HEAD `552d917` 在 A 線 `7d87d0b` 上 rebase 後 | 3a 164/164、3b 87/87、3c 491/491、upstream 4/4 |
| 三份共用測試檔 | 與 A 線逐位元組一致 |
| B2 狀態 | `READY_FOR_TARGETED_REVIEW` |

**B 線沒有被我弄壞**，但每一輪都要 rebase 吸收我的變更。

## 3. G6 的歸屬

```
G6 的三段                                          所在檔案                     歸屬
──────────────────────────────────────────────────────────────────────────────
1 hook 產出 additionalContext                      lib/omos/entry/session_start.rb  **未指派**
2 Host 把 context 送進模型                          平台                          兩線都碰不到
3 AI 載入 skill 並開口                              skills/weekly-review/SKILL.md    **B 線**（§3.1）
```

第 2 段**不可修**。所以「沒開口」時能改的是第 1 段（提示的字怎麼寫）與
第 3 段（skill 的 description 與步驟）。

**`entry/session_start.rb` 兩份清單都沒列到** —— 那正是第 1 段所在的檔案。

### 要 Owner 裁決

| | 做法 |
|---|---|
| **M1（建議）** | G6 歸 **B 線**；`entry/session_start.rb` 一併指派給 B。理由：skill 的所有權已在 B，而第 1 段與第 3 段是同一條觸發鏈，拆開等於讓兩個人改一件事 |
| **M2** | G6 歸 **A 線**；`skills/` 與 `entry/session_start.rb` 一起移到 A |
| **M3** | 照字面拆：第 1 段 A、第 3 段 B。**不建議** —— 一條鏈兩個人改，正是 B2／B4 這幾輪卡住的形狀 |

## 4. 要 Owner 一併裁決：`cli.rb` 與 `review_ledger.rb` 怎麼算

| | 做法 |
|---|---|
| **N1（建議）** | **追認**。這兩個檔的變更都在已核准的卡（E／F1／G1）範圍內，而且 B 線已確認相容。把它們改列為「A 可寫，B 需要時提需求」——與 `contract.rb`／`runtime.rb` 同一待遇 |
| **N2** | 維持 B 單一 writer，**把這兩個檔的變更交還 B 重做**。代價是已 GO 的 G1 要重走一次 |
| **N3** | 共同 writer。**不建議** —— 切分文件 §4 的整個設計就是為了避免這個 |

## 5. 不在本文範圍

- G1 L4 已 GO，不因本文重開
- B4 維持 DEFERRED
- G2～G5 維持待處理
