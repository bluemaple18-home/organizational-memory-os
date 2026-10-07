# 真人驗收｜一步一貼

```
涵蓋   存進去 → 查核 → 你同意 → 叫出來 → 改掉記錯的 → 作廢後不再叫出
環境   沙箱（mktemp 開在 /private/tmp），不碰你的家目錄、不改排程
耗時   約三分鐘
包     ~/OMOS-Personal-Memory-728d657.zip
       SHA-256 7831362c448f4015582a163d3bf29bf2b7b6122c1b1e12522acb9254593cda44
```

## 最省事的做法：跑一支腳本

```bash
bash /Users/matt/Documents/ChatGPT/知識庫/.work/handoff/驗收.sh
```

它會走完全部步驟，中間**停下來問你兩次**，你打字回答就好。
沙箱結束自動清掉，腳本裡沒有 `exit`，不會關掉你的視窗。

四條路徑都實測過：同意、第一次就拒絕、同意存進去但拒絕作廢、直接按 Enter。

> 想自己一步一步看清楚每個指令在做什麼，才看下面的手動版。

## 怎麼用這份文件（手動版）

**一步貼一段，從頭做到尾，不要跳。** 每步底下都有「你會看到」——
對不上就停下來跟我說，不要往下走。

全部在**同一個 subshell**裡做，所以中間不要關視窗、不要開新 tab。

---

## 第 0 步｜開 subshell 並解開交付包

```bash
bash
```

看到提示字元換行了就對了（你現在在 subshell 裡）。接著貼這一整段：

```bash
D="$(mktemp -d /private/tmp/omos-acceptance.XXXXXX)"
mkdir -p "$D/home"
unzip -q ~/OMOS-Personal-Memory-728d657.zip -d "$D"
T="$D/OMOS-Personal-Memory"
ST="$D/home/.omos/personal-memory/personal.db"
RB=/opt/homebrew/opt/ruby@3.4/bin/ruby
export HOME="$D/home"
B() { BUNDLE_GEMFILE="$T/Gemfile" "$T/exe/omos-personal-memory" "$@"; }
RUN() { BUNDLE_GEMFILE="$T/Gemfile" "$RB" -rbundler/setup "$@"; }
echo "沙箱： $D"
```

**你會看到**

```
沙箱： /private/tmp/omos-acceptance.XXXXXX
```

> `export HOME` 只在這個 subshell 裡成立，第 15 步 `exit` 就自動恢復。
> 沙箱是 `mktemp` 開的唯一目錄，不會撞到你家目錄裡任何東西。
>
> `B` 是產品本身，`RUN` 是用產品的 Ruby 環境跑小腳本。
> **兩個都一定要帶 `BUNDLE_GEMFILE`** —— 我第一版漏了，結果第 12、13 步
> 直接報 `cannot load such file -- sqlite3`。

---

## 第 1 步｜把三支小腳本寫進沙箱

後面有三個地方要從資料庫撈東西。先寫好，之後只要一行就能叫。

```bash
cat > "$D/evidence.rb" <<'RUBY'
require "sqlite3"; require "json"
db = SQLite3::Database.new(ARGV[0], readonly: true)
row = db.execute("select resource_json from memory_rows where kind=? limit 1",
                 ["MemorySupportLink"]).first
puts JSON.parse(row[0])["evidence_ref"]
RUBY

cat > "$D/rows.rb" <<'RUBY'
require "sqlite3"
db = SQLite3::Database.new(ARGV[0], readonly: true)
db.execute("select kind, count(*) from memory_rows group by kind order by kind")
  .each { |k, n| puts "  #{k} = #{n}" }
RUBY

cat > "$D/show.rb" <<'RUBY'
require "sqlite3"; require "json"
db = SQLite3::Database.new(ARGV[0], readonly: true)
all = ->(k) { db.execute("select resource_json from memory_rows where kind=?", [k])
                .map { |r| JSON.parse(r[0]) } }

rec = all.("PersonalMemoryRecord").first
puts "① 記憶"
puts "   內容       #{rec.dig("content", "statement_or_structured_content").lines.first.strip}"
puts "   列上狀態   #{rec["record_status"]}"
puts "   scope_mode #{rec.dig("applicability", "scope_mode")}"

v = all.("VerificationReceipt").find { |x| x["receipt_id"] == rec["governance"]["verification_receipt_ref"] }
puts "② 查核       #{v["verification_status"]}，#{v["checks"].size} 條檢查"

a = all.("AcceptanceReceipt").find { |x| x["acceptance_ref"] == rec["governance"]["personal_acceptance_ref"] }
puts "③ 你的同意   #{a["decision"]} / 由 #{a["decided_by"]} 決定"
puts "   你說的話   #{a["answer"]}"
puts "   它問你的   #{a["question"][0, 46]}…"

s = all.("MemorySupersessionReceipt").first
if s
  puts "④ 更正       #{s["correction_kind"]} → #{s["resulting_record_status"]}"
  puts "   舊的紀錄   #{s["old_record_ref"] == rec["record_id"] ? "仍然指向同一筆，沒有被刪掉" : "對不上"}"
end
RUBY

echo "三支腳本就緒"
```

**你會看到**：`三支腳本就緒`

---

## 第 2 步｜安裝到沙箱

```bash
B setup --home "$D/home" --owner urn:omos:employee:matt --tenant t-clickforce --no-schedule
```

**你會看到**（最後一行）

```
doctor: 25 OK / 5 WARN / 0 FAIL
```

**0 FAIL 才往下走。** 那 5 個 WARN 是這台機器上無法觀測的項目（Host 觸發、
信任鏈之類），跟這次驗收無關。

> `--no-schedule` 表示不碰你的排程。

---

## 第 3 步｜存一筆決定進去

```bash
cat > "$D/決定-WAL.md" <<'TXT'
# 改用 WAL 模式

備份只要帶走 .db 就好。
TXT

B import "$D/決定-WAL.md" --store "$ST" --memory-kind DECISION
C=$(B read --store "$ST" | awk '$1=="PersonalMemoryCandidate"{print $2}')
echo "提案編號： $C"
```

**你會看到**：`提案編號： urn:omos:personal-memory:candidate:...`

**此時它只是「提案」，還不是記憶。** 下一步會驗這件事。

---

## 第 4 步｜查核這筆提案

```bash
B promote verify --store "$ST" --candidate "$C" | tee "$D/verify.out"
R=$(awk '$1=="receipt"{print $2}' "$D/verify.out")
echo "查核收據： $R"
```

**你會看到**：`查核 PASS`，底下六條都 `PASS`，然後收據編號。

> 查的是**證據支撐解析不解析得到**（檔案在不在、連結指得到不到），
> **不是**「這句話內容是不是真的」。那個只有你知道。

---

## 第 5 步｜它把要採納的內容攤給你看，然後問你

```bash
B promote ask --store "$ST" --candidate "$C" --receipt "$R"
```

**你會看到**：先印出全文，最後一行是

```
要把這筆正式收進你的記憶嗎？（DECISION：改用 WAL 模式）［urn:omos:...］
```

**這就是 Owner 當初要的那一步：先展示，再逐筆問。**

---

## 第 6 步｜★ 你回答（整件事的重點）

```bash
B promote accept --store "$ST" --candidate "$C" --receipt "$R" --answer "好，收進來"
```

**你會看到**

```
已升格成記憶：urn:omos:personal-memory:record:...
```

**只有這一步能讓它變成記憶。** 匯入不行、查核不行、關帳不行。

> **想試拒絕**：把 `accept` 換成 `decline`，答案換成「不要」。
> 預期「保留為提案（未同意升格）」，而且資料庫裡**不會有** Record。
> 試完要回來重做第 6 步，否則後面沒東西可改。

---

## 第 7 步｜叫出來

```bash
B recall --store "$ST" --intent "WAL 備份"
```

**你會看到**

```
已查核並經你同意的記憶（DECISION）
  # 改用 WAL 模式
  備份只要帶走 .db 就好。
  最後查核: ...
（用了 N／4000 字元）
```

**它只給經你同意過的東西，而且會報用掉多少篇幅。**

---

## 第 8 步｜問不相關的，它應該什麼都不給

```bash
B recall --store "$ST" --intent "量子編織"
```

**你會看到**：`沒有相關的記憶。`

**不會硬塞。** 這是刻意的——不相關還塞給你，記憶就變噪音。

---

## 第 9 步｜提出更正（假設這筆記錯了）

```bash
REC=$(B read --store "$ST" | awk '$1=="PersonalMemoryRecord"{print $2}')
EV=$(RUN "$D/evidence.rb" "$ST")
echo "證據支撐： $EV"
B correct propose --store "$ST" --record "$REC" --kind INVALIDATE --evidence "$EV" | tee "$D/prop.out"
P=$(awk '$1=="提案"{print $2}' "$D/prop.out")
echo "更正提案： $P"
```

**你會看到**：更正提案的編號。

> `INVALIDATE` 是「這筆作廢」。另外還有「補充」「取代」等種類，
> 這次只驗作廢這一種。

---

## 第 10 步｜查核更正，然後它問你

```bash
B correct verify --store "$ST" --proposal "$P" | tee "$D/cverify.out"
CR=$(awk '$1=="receipt"{print $2}' "$D/cverify.out")
B correct ask --store "$ST" --proposal "$P" --receipt "$CR"
```

**你會看到**：`查核 PASS`，然後

```
要作廢這筆記憶嗎？（改用 WAL 模式）［urn:omos:...］
```

**更正也要問你。** 不是只有存進去要問。

---

## 第 11 步｜★ 你同意作廢

```bash
B correct apply --store "$ST" --proposal "$P" --receipt "$CR" --answer "對，這筆記錯了"
```

**你會看到**

```
已生效：INVALIDATED
舊的紀錄仍然保留：urn:omos:personal-memory:record:...
```

---

## 第 12 步｜確認叫不出來了，但紀錄還在

```bash
B recall --store "$ST" --intent "WAL 備份"
RUN "$D/rows.rb" "$ST"
```

**你會看到**

```
沒有相關的記憶。
  AcceptanceReceipt = 2
  MemoryCorrectionProposal = 1
  MemorySupersessionReceipt = 1
  MemorySupportLink = 2
  PersonalMemoryCandidate = 1
  PersonalMemoryRecord = 1      ← 還在，沒有被刪掉
  VerificationReceipt = 2
```

**這就是「更正不是刪除」**：作廢之後不再召回，但那一列永遠留著。
資料庫設了觸發器，就地改寫會被擋下。

---

## 第 13 步｜把四樣東西讀回來（驗收條文本身）

```bash
RUN "$D/show.rb" "$ST"
```

**你會看到**

```
① 記憶
   內容       # 改用 WAL 模式
   列上狀態   ACTIVE
   scope_mode EMPLOYEE_PRIVATE
② 查核       PASS，6 條檢查
③ 你的同意   ACCEPTED / 由 USER 決定
   你說的話   好，收進來
   它問你的   要把這筆正式收進你的記憶嗎？（DECISION：改用…
④ 更正       INVALIDATE → INVALIDATED
   舊的紀錄   仍然指向同一筆，沒有被刪掉
```

**這四行就是驗收要的東西。** Owner 當初的條文是「必須證明同意後真的產生
Record，且能讀回內容與查核、確認紀錄，不能只改狀態或顯示成功」——
①是內容、②是查核、③是你的同意、④是更正紀錄，全部從資料庫撈出來的。

> **為什麼①的「列上狀態」還是 `ACTIVE`**：那是**建立當時**的事實。
> 現況由④那張收據表達。資料庫不可就地改寫，所以狀態不會回頭被改——
> 這是契約明文禁止的，不是 bug。

---

## 第 14 步｜順便看一下清單顯示對了

```bash
B inbox list --store "$ST"
```

**你會看到** 狀態寫 `PROMOTED`、`已查核並經你同意的記憶`。

以前這裡會把已升格的那筆還標成 `PROPOSED`（因為只看列上的建立時狀態）。
現在顯示現況。

---

## 第 15 步｜收尾

**先在 subshell 裡刪掉這次的沙箱**（離開之後 `$D` 就沒了，刪不到）：

```bash
echo "$D"
rm -rf "$D"
```

確認印出來的是 `/private/tmp/omos-acceptance.XXXXXX` 再刪。然後離開：

```bash
exit
```

回到原本的 shell，確認環境正常：

```bash
echo "$HOME"
```

**應該印出 `/Users/matt`。**

> 忘記刪沙箱也沒關係，它在 `/private/tmp`，重開機就不見了。
> 想手動清：`ls -d /private/tmp/omos-acceptance.*` 看一下再刪。

---

## 不得宣稱的一句話

> **不得宣稱「真人同意不可偽造」。** 交付的是**可稽核的**正式問答路徑。

你答的話會原樣存著、攤在你眼前（第 13 步的③），模型也跳不過「正式問句」
那一步——跳過會被 `PMR_ACCEPTANCE_WITHOUT_RECORDED_REQUEST` 擋下。

但你跟 AI 共用同一個 shell，所以軟體證明不了那句話一定是你本人打的。
要做到不可偽造需要一個模型寫不進去的 Host 原生確認通道，不在目前範圍。

## 全程不會碰到的東西

```
你的家目錄          沙箱在 /private/tmp，setup 只寫進 $D/home
你的排程            --no-schedule
殘留的空資料庫      ~/.omos/personal-memory/personal.db 依你的指示保留，未動
```
