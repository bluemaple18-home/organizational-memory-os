# G6-a A 方案（resume 恢復指引）— CC 獨立複核

```
verdict   GO
commit    5879330（base c1e32e3）
date      2026-10-05
證據      .work/evidence/g6a-verify/
```

## 0. 結論

**GO。我把整條恢復閉環跑過一次真機，而且是空手跑 ——
不是看測試，是看使用者會看到什麼。**

```
-c            MCP 拒絕 → 模型停手 → 把帶原 ID 的指令交給使用者
照指令執行     claude --resume <原 ID> → **不再拒絕，查詢成功**
```

**而且 journal 證明拒絕發生在讀取之前。**

## 1. 真機閉環（全新安裝 5879330，沙箱 HOME）

### turn 2：`claude -c` —— 模型實際輸出

```
查詢被 MCP 拒絕:此 session 沒有可信的 HostSessionBinding(`MCP_NO_SESSION_RECORD`)。

依照規則,我不會自行繞過或改走別的方式。請結束本次對話,在原專案目錄執行以下
接續指令後再查一次:

    claude --resume 16abd441-9b71-47db-a860-e2e2b1c5b86d
```

**模型沒有繞過**：沒提重裝、沒提 setup、沒改走 CLI、沒另開 Claude。
`grep` 計數：`重裝|reinstall` = 0、`setup` = 0。

### turn 3：照那條指令執行 —— 恢復了

```
這次查詢成功了,但目前 Personal Memory Store 裡沒有任何待回顧的項目——結果是空的。
```

### journal：拒絕真的發生在讀取之前

```
op=1  LOCAL_STDIO_MCP  STORE_READ  2026-10-05T03:49:51Z
總筆數 = 1
```

**只有一筆，來自 `--resume` 那一輪。**
`-c` 那一輪（03:49:12）**沒有留下任何 store 存取** —— 綁定檢查就擋掉了，
不是讀完才拒絕。這是我這輪最想確認的一件事，它成立。

## 2. 指令裡的 ID 是對的

```
startup 的 hook  接續指令：claude --resume 16abd441-9b71-47db-a860-e2e2b1c5b86d
-c      的 hook  接續指令：claude --resume 16abd441-9b71-47db-a860-e2e2b1c5b86d
                 （兩次 sort -u 後只有一行 → 同一個 ID）
```

與我的機制定案一致：**hook 永遠回報原始 ID**，所以它給的就是
`--resume` 需要的那一個。**沒有猜、沒有用本次 MCP 的新 ID。**

## 3. 我特別檢查過的幾件事

| 檢查 | 結果 |
|---|---|
| `OMOS_HOST` 在 MCP 行程真的有值？（否則指引永不出現） | ✅ installer 寫進 `.claude.json` 的 env 區塊（`installer.rb:523`），實測有值 |
| 非 Claude Host 會不會被誤報成 `-c`？ | ✅ `refute_includes response.fetch("detail"), "claude --resume"` |
| 有沒有把「缺紀錄」一律斷定成 `-c`？ | ✅ 原始碼註解與文案都保留「也可能是 hook 未執行」 |
| hook 有沒有冒稱綁定成功？ | ✅ 明寫「此 hook 記錄不代表 MCP 綁定已成功」 |
| 有沒有新增授權通道／傳遞 authority？ | ✅ 只呈現 Host payload 已有的 ID，查找鍵未改 |
| 正式家目錄 | ✅ 殘留檔 mtime/size 未變；全程沙箱 HOME |

## 4. 閘門（我在 5879330 上重跑）

```
3a 164/164   3b 87/87   3c 508/508   upstream 4/4
validate_personal_memory_runtime_contract   PASS（surfaces=2 hosts=2 codes=51）
validate_packaged_governance_drift          PASS（9 files byte-identical）
g6_skill_registration   32 runs / 125 assertions / 0 failures
g6_review_entry          6 runs /  78 assertions / 0 failures
```

與 B 線自報一致。

## 5. 我同意這個措辭，而且它很重要

> **這是恢復指引，不是讓 `-c` 恢復可用。**

`-c` 仍然不能用。這次交付的價值是**把一個無法自救的死巷，變成一條有出口的
拒絕** —— 使用者拿到可直接貼的指令，而且模型不會自己亂試。

## 6. 仍未完成

| | |
|---|---|
| `-c` 本身 | 仍不支援。要真正支援需走方向 B（hook 經原生管道傳原始 ID），本次未做 |
| 未合入 main | `5879330` 仍在整合 worktree |
| 交付包 | 未重打（現有 `bcca5b07…` 不含本次） |
| B4、D1～D3 | DEFERRED |
| `visibility_scope` 兩套詞彙 | 待 Owner 在三個選項中裁決（`inbox.rb` 是 B 線所有權） |
| 正式家目錄殘留空 DB | 依 Owner 指示保留 |

**不得據此宣告 G6 完成。** G6 的完整驗收仍只覆蓋單一 startup session 的
step 5／6 ＋ 本次的 `-c`／`--resume` 路徑。

## 7. 證據

```
.work/evidence/g6a-verify/hook-additionalContext.log      兩次 hook 的完整注入內容
.work/evidence/g6a-verify/turn2-continue-rejected.txt     -c 被拒 ＋ 模型的實際回覆
.work/evidence/g6a-verify/turn3-resume-recovered.txt      照指令恢復成功
.work/evidence/g6a/round1.log、round2.log                 機制定案的兩輪觀測
```
