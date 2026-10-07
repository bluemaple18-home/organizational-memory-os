# 真人驗收｜完整一條鏈

```
取代     EMEM-PROMOTION-OWNER-ACCEPTANCE-ENTRY-20261005.md（那份只涵蓋升格）
涵蓋     存進去 → 查核 → 你同意 → 叫出來 → 改掉記錯的 → 作廢後不再叫出
環境     沙箱 HOME，不碰正式家目錄、不改正式排程
耗時     約三分鐘
包       ~/OMOS-Personal-Memory-728d657.zip
         SHA-256 7831362c448f4015582a163d3bf29bf2b7b6122c1b1e12522acb9254593cda44
```

## 這一步要證明什麼

> Owner 2026-10-05 的裁決：「驗收必須證明同意後真的產生 Record，且能讀回內容與
> 查核、確認紀錄，不能只改狀態或顯示成功。」

自動測試已經用 SQLite 直讀證明過了。**這一步要你自己答一次** ——
因為「使用者明確同意」這件事該由你本人產生，不是由測試產生。

我自己整套跑過一遍，所以照著打一定會成功。

## 0. 準備

**整套在 subshell 裡做**，所以它改的 `HOME` 不會影響你目前這個 terminal
——離開 subshell 就自動恢復，不需要收尾清環境變數。

先開 subshell（往後每一段都在這個 subshell 裡打）：

```bash
bash
```

然後：

```bash
D="$(mktemp -d /private/tmp/omos-acceptance.XXXXXX)"   # 每次都是新目錄
echo "沙箱： $D"
mkdir -p "$D/home"
unzip -q ~/OMOS-Personal-Memory-728d657.zip -d "$D"

T="$D/OMOS-Personal-Memory"
ST="$D/home/.omos/personal-memory/personal.db"
export HOME="$D/home"              # 只在這個 subshell 裡成立
B() { BUNDLE_GEMFILE="$T/Gemfile" "$T/exe/omos-personal-memory" "$@"; }

B setup --home "$D/home" --owner urn:omos:employee:matt --tenant t-clickforce --no-schedule
```

> **為什麼用 `mktemp`**：review 2026-10-07 抓到我上一版把沙箱寫成固定的
> `$HOME/omos-acceptance`，下一行就 `rm -rf`。你如果剛好已經有同名資料夾，
> 裡面的東西會被無條件刪掉——**而那就在你真正的家目錄裡**，和本文件
> 「正式家目錄全程不會被碰」的說法直接矛盾。我已重現過：放一個
> `keep.txt` 進去，跑完就消失了。
>
> `mktemp -d` 每次產生一個新的唯一目錄，不可能撞到你已有的東西，收尾也只刪
> 它回傳的那一個路徑。路徑全部加引號。

**預期**：`doctor: 25 OK / 5 WARN / 0 FAIL`
（5 個 WARN 是 Host trigger／trust 等在這台機器上無法觀測的項目，與本次無關。）

## 1. 存進去

```bash
cat > "$D/決定-WAL.md" <<'TXT'
# 改用 WAL 模式

備份只要帶走 .db 就好。
TXT

B import "$D/決定-WAL.md" --store "$ST" --memory-kind DECISION
C=$(B read --store "$ST" | awk '$1=="PersonalMemoryCandidate"{print $2}')
```

此時它只是**提案**，還不是記憶。

## 2. 查核

```bash
B promote verify --store "$ST" --candidate "$C"
R=$(B promote verify --store "$ST" --candidate "$C" | awk '$1=="receipt"{print $2}')
```

**預期**：`查核 PASS`，底下六條 `PASS`。
查的是**證據支撐是否解析得到**，不是「內容是不是真的」。

## 3. 展示並問你

```bash
B promote ask --store "$ST" --candidate "$C" --receipt "$R"
```

**預期**：先印出要採納的內容全文，然後問

```
要把這筆正式收進你的記憶嗎？（DECISION：改用 WAL 模式）［urn:omos:...］
```

## 4. ★ 你回答

```bash
B promote accept --store "$ST" --candidate "$C" --receipt "$R" --answer "好，收進來"
```

**預期**：`已升格成記憶：urn:omos:personal-memory:record:...`

> 想試拒絕：把 `accept` 換成 `decline`。預期「保留為提案（未同意升格）」，
> 而且資料庫裡**不會有** Record。

## 5. 叫出來

```bash
B recall --store "$ST" --intent "WAL 備份"
```

**預期**

```
已查核並經你同意的記憶（DECISION）
  # 改用 WAL 模式
  備份只要帶走 .db 就好。
  最後查核: ...
（用了 N／4000 字元）
```

換個不相關的問法試試，應該什麼都不給、並說明為什麼：

```bash
B recall --store "$ST" --intent "量子編織"
```

## 6. 改掉記錯的

```bash
REC=$(B read --store "$ST" | awk '$1=="PersonalMemoryRecord"{print $2}')
EV=$(BUNDLE_GEMFILE="$T/Gemfile" /opt/homebrew/opt/ruby@3.4/bin/ruby -rbundler/setup \
  -rsqlite3 -rjson -e '
  db=SQLite3::Database.new(ARGV[0],readonly:true)
  puts JSON.parse(db.execute("select resource_json from memory_rows where kind=? limit 1",
    ["MemorySupportLink"])[0][0])["evidence_ref"]' "$ST")

B correct propose --store "$ST" --record "$REC" --kind INVALIDATE --evidence "$EV"
P=$(B correct propose --store "$ST" --record "$REC" --kind INVALIDATE --evidence "$EV" \
  | awk '$1=="提案"{print $2}')
B correct verify --store "$ST" --proposal "$P"
CR=$(B correct verify --store "$ST" --proposal "$P" | awk '$1=="receipt"{print $2}')
B correct ask --store "$ST" --proposal "$P" --receipt "$CR"
```

**預期**：`要作廢這筆記憶嗎？（改用 WAL 模式）［...］`

```bash
B correct apply --store "$ST" --proposal "$P" --receipt "$CR" --answer "對，這筆記錯了"
```

**預期**

```
已生效：INVALIDATED
舊的紀錄仍然保留：urn:omos:personal-memory:record:...
```

## 7. 作廢後不再叫出來，但紀錄還在

```bash
B recall --store "$ST" --intent "WAL 備份"
```

**預期**：`沒有相關的記憶。`

```bash
BUNDLE_GEMFILE="$T/Gemfile" /opt/homebrew/opt/ruby@3.4/bin/ruby -rbundler/setup -rsqlite3 -e '
db=SQLite3::Database.new(ARGV[0],readonly:true)
db.execute("select kind,count(*) from memory_rows group by kind order by kind")
  .each { |k,n| puts "  #{k} = #{n}" }' "$ST"
```

**預期**

```
  AcceptanceReceipt = 2
  MemoryCorrectionProposal = 1
  MemorySupersessionReceipt = 1
  MemorySupportLink = 2
  PersonalMemoryCandidate = 1
  PersonalMemoryRecord = 1      ← 還在，沒有被刪掉
  VerificationReceipt = 2
```

**這就是「更正不是刪除」** —— 作廢之後不再召回，但那一列永遠留著。

## 8. 從資料庫讀回三樣東西（Owner 裁決的驗收條文）

```bash
BUNDLE_GEMFILE="$T/Gemfile" /opt/homebrew/opt/ruby@3.4/bin/ruby -rbundler/setup \
  -rsqlite3 -rjson -e '
db=SQLite3::Database.new(ARGV[0],readonly:true)
g=->(k){ db.execute("select resource_json from memory_rows where kind=?",[k])
           .map{|r| JSON.parse(r[0])} }
rec=g.("PersonalMemoryRecord").first
puts "① 記憶 #{rec["record_id"][-12..]} #{rec["record_status"]}"
puts "   內容 #{rec.dig("content","statement_or_structured_content").lines.first.strip}"
puts "   governance scope_mode=#{rec.dig("applicability","scope_mode")}" \
     " ownership_mode=#{rec["governance"]["ownership_mode"]}" \
     " visibility_scope=#{rec["governance"]["visibility_scope"]}"
v=g.("VerificationReceipt").find{|x| x["receipt_id"]==rec["governance"]["verification_receipt_ref"]}
puts "② 查核 #{v["verification_status"]}，#{v["checks"].size} 條檢查"
a=g.("AcceptanceReceipt").find{|x| x["acceptance_ref"]==rec["governance"]["personal_acceptance_ref"]}
puts "③ 你的同意 #{a["decision"]} / #{a["decided_by"]}"
puts "   你說的話 #{a["answer"]}"
s=g.("MemorySupersessionReceipt").first
puts "④ 更正 #{s["correction_kind"]} → #{s["resulting_record_status"]}"
puts "   舊的 ref 仍保留 #{s["old_record_ref"]==rec["record_id"]}"' "$ST"
```

**預期**

```
① 記憶 ...  ACTIVE
   內容 # 改用 WAL 模式
   governance scope_mode=EMPLOYEE_PRIVATE ownership_mode=EMPLOYEE_CONTROLLED visibility_scope=SELF_ONLY
② 查核 PASS，6 條檢查
③ 你的同意 ACCEPTED / USER
   你說的話 好，收進來
④ 更正 INVALIDATE → INVALIDATED
   舊的 ref 仍保留 true
```

**這四行就是驗收要的東西。**
（列上的 `record_status` 仍是 `ACTIVE` —— 那是建立當時的事實，現況由 ④ 的
receipt 表達。資料庫不可就地改寫，那是契約明文禁止的。）

## ⚠️ 有一格以前是錯的，現在對了

```bash
B inbox list --store "$ST"
```

以前這裡會把已升格的那筆標成 `PROPOSED`。現在顯示現況。

## 不得宣稱的一句話

> **不得宣稱「真人同意不可偽造」。** 交付的是**可稽核的**正式問答路徑。

你答的話會原樣存著、攤在你眼前，模型也跳不過「正式問句」那一步
（跳過會被 `PMR_ACCEPTANCE_WITHOUT_RECORDED_REQUEST` 擋下）。
但你們共用同一個 shell，所以軟體證明不了那句話一定是你打的。
要做到不可偽造需要一個模型寫不進去的 Host 原生確認通道，不在目前範圍。

## 收尾

**先在 subshell 裡刪掉這次的沙箱**（離開之後 `$D` 就沒了，刪不到）：

```bash
echo "$D"                 # 確認是 /private/tmp/omos-acceptance.XXXXXX 這種路徑
rm -rf "$D"
```

然後離開 —— `HOME` 與所有變數自動恢復，不需要 `unset` 任何東西：

```bash
exit
```

回到原本的 shell，確認 `HOME` 正常：

```bash
echo "$HOME"              # 應該是 /Users/matt
```

**你的家目錄全程不會被碰**：沙箱由 `mktemp -d` 開在 `/private/tmp` 底下，
`setup` 只寫進 `$D/home`，收尾只刪 `mktemp` 回傳的那一個路徑。
那個殘留的空資料庫依你的指示保留，未動。

> 忘記在 subshell 裡刪也沒關係——它在 `/private/tmp`，重開機就不見了。
> 想手動清：`ls -d /private/tmp/omos-acceptance.*` 看一下再刪。

> **為什麼不用 `unset HOME`**：review 2026-10-07 抓到我第一版在收尾直接
> `unset HOME`。你如果繼續用同一個 terminal，`HOME` 就消失了，之後很多指令
> 會壞掉。改成 subshell 之後這個風險從根本不存在。
