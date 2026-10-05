# 真人驗收入口｜提案真的變成記憶

```
卡片     .work/CARD-PERSONAL-PROMOTION-TO-RECORD-20261005.md 的 A10
狀態     review 已 GO（22bfb93），只剩這一步
環境     沙箱 HOME，不碰正式家目錄、不改正式排程
耗時     約兩分鐘
```

## 這一步要證明什麼

> Owner 的裁決：「驗收必須證明同意後真的產生 Record，且能讀回內容與查核、
> 確認紀錄，不能只改狀態或顯示成功。」

自動測試已經用 SQLite 直讀證明過了。**這一步要你自己答一次**，
因為「使用者明確同意」這件事該由你本人產生，不是由測試產生。

## 照著打（五段，複製貼上即可）

### 0. 準備沙箱

```bash
cd /Users/matt/Documents/ChatGPT/知識庫/product/personal-memory
export D=/tmp/omos-owner-acceptance && rm -rf $D && mkdir -p $D
export HOME=$D ST=$D/personal.db
B() { BUNDLE_GEMFILE=$PWD/Gemfile ./exe/omos-personal-memory "$@"; }

cat > "$D/決定-WAL.md" <<'TXT'
# 改用 WAL 模式

這週決定把 SQLite 的 journal mode 從 DELETE 改成 WAL，因為要支援一邊寫入
一邊讀取。副作用是會多出 -wal 與 -shm 兩個檔案，備份時要一起帶走。
TXT

B init --store "$ST"
B import "$D/決定-WAL.md" --store "$ST" --memory-kind DECISION \
  --owner urn:omos:employee:matt --tenant t-clickforce
export C=$(B read --store "$ST" | awk '$1=="PersonalMemoryCandidate"{print $2}')
```

### 1. 查核

```bash
B promote verify --store "$ST" --candidate "$C"
export R=$(B promote verify --store "$ST" --candidate "$C" | awk '$1=="receipt"{print $2}')
```

**預期**：`查核 PASS`，底下六條 `PASS`，最後一條會說
「evidence 與 source anchor 解析到同一份 envelope（profile MARKDOWN_TEXT_V1）」。

### 2. 展示並問

```bash
B promote ask --store "$ST" --candidate "$C" --receipt "$R"
```

**預期**：先印出要採納的內容全文，然後問

```
要把這筆正式收進你的記憶嗎？（DECISION：改用 WAL 模式）［urn:omos:...candidate:...］
```

### 3. 你回答

```bash
B promote accept --store "$ST" --candidate "$C" --receipt "$R" --answer "好，這筆要留著"
```

**預期**

```
已記下：ACCEPTED　你的回答：好，這筆要留著
已升格成記憶：urn:omos:personal-memory:record:...
```

> 想試拒絕的話，把 `accept` 換成 `decline`。預期是
> 「保留為提案（未同意升格）」，而且資料庫裡**不會有** Record。

### 4. 從資料庫讀回三樣東西

```bash
BUNDLE_GEMFILE=$PWD/Gemfile /opt/homebrew/opt/ruby@3.4/bin/ruby -rbundler/setup -rsqlite3 -rjson -e '
db=SQLite3::Database.new(ARGV[0],readonly:true)
g=->(k){ db.execute("select resource_json from memory_rows where kind=?",[k]).map{|r| JSON.parse(r[0])} }
rec=g.("PersonalMemoryRecord").first
puts "① 記憶 #{rec["record_id"][-12..]} #{rec["record_status"]}"
puts "   內容 #{rec.dig("content","statement_or_structured_content").lines.first.strip}"
v=g.("VerificationReceipt").find{|x| x["receipt_id"]==rec["governance"]["verification_receipt_ref"]}
puts "② 查核 #{v["verification_status"]}，#{v["checks"].size} 條檢查"
a=g.("AcceptanceReceipt").find{|x| x["acceptance_ref"]==rec["governance"]["personal_acceptance_ref"]}
puts "③ 你的同意 #{a["decision"]} / #{a["decided_by"]}"
puts "   你說的話 #{a["answer"]}"' "$ST"
```

**預期**

```
① 記憶 ...  ACTIVE
   內容 # 改用 WAL 模式
② 查核 PASS，6 條檢查
③ 你的同意 ACCEPTED / USER
   你說的話 好，這筆要留著
```

**這三行就是驗收要的東西**：記憶真的存在、內容讀得回、查核與你的同意都讀得回。

### 5. 以後不會再問你同一筆

```bash
B review due --store "$ST"
```

**預期**：不再列出這一筆。

## ⚠️ 有一格現在還是錯的，我先講

```bash
B inbox list --store "$ST"
```

**這裡仍然會顯示那一筆、而且標成 `PROPOSED`。**

原因：資料庫是 append-only，candidate 那一列的狀態永遠是建立當時的
`PROPOSED`，升格不會回去改它。「現在被接受了」要從記憶那一列反查，而我這輪
只在每週回顧的佇列做了反查，`inbox list` 沒做。

**這是 reviewer 標的 P2，已另開卡**
（`CARD-PERSONAL-EFFECTIVE-STATE-PROJECTION-20261005`），不阻擋本輪。
看到它顯示 `PROPOSED` 是預期的，不是你操作錯。

## 一句不得宣稱的話（reviewer 的限制）

> **不得宣稱「真人同意不可偽造」。** 本輪交付的是**可稽核的**正式問答路徑。

你答的話會原樣存著、攤在你眼前，而且模型無法跳過「正式問句」這一步。
但模型與你共用同一個 shell，所以軟體層證明不了那句話一定是你打的。
要做到不可偽造需要一個模型寫不進去的 Host 原生確認通道，那不在本輪。

## 收尾

```bash
rm -rf /tmp/omos-owner-acceptance
unset HOME ST C R D   # 或直接關掉這個 terminal
```

正式家目錄全程沒被碰；那個殘留的空資料庫依你的指示保留，未動。
