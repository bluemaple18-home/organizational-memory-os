#!/bin/bash
# 個人記憶 真人驗收 — 一行跑完，中間會停下來問你兩次
#
# 用法：  bash .work/handoff/驗收.sh
#
# 全程在 mktemp 開的沙箱裡，不碰你的家目錄、不改排程、不動殘留的空資料庫。
# 結束自動清掉。沒有 exit，不會關掉你的視窗。

set -u
ZIP="$HOME/OMOS-Personal-Memory-728d657.zip"
RB=/opt/homebrew/opt/ruby@3.4/bin/ruby

[ -f "$ZIP" ] || { echo "找不到交付包：$ZIP"; exit 1; }

D="$(mktemp -d /private/tmp/omos-acceptance.XXXXXX)"
trap 'rm -rf "$D"' EXIT          # 不管怎麼結束都清掉
mkdir -p "$D/home"
unzip -q "$ZIP" -d "$D"
T="$D/OMOS-Personal-Memory"
ST="$D/home/.omos/personal-memory/personal.db"
export HOME="$D/home"            # 只在這支腳本的行程裡成立
B() { BUNDLE_GEMFILE="$T/Gemfile" "$T/exe/omos-personal-memory" "$@"; }
RUN() { BUNDLE_GEMFILE="$T/Gemfile" "$RB" -rbundler/setup "$@"; }

line() { printf '\n%s\n' "────────────────────────────────────────────"; }

line; echo "第 1 步　安裝到沙箱：$D"
B setup --home "$D/home" --owner urn:omos:employee:matt \
        --tenant t-clickforce --no-schedule | grep -o "doctor: .*" | head -1
echo "（要看到 0 FAIL。那 5 個 WARN 是這台機器上測不到的項目，與驗收無關。）"

line; echo "第 2 步　存一筆決定進去"
printf '# 改用 WAL 模式\n\n備份只要帶走 .db 就好。\n' > "$D/決定-WAL.md"
B import "$D/決定-WAL.md" --store "$ST" --memory-kind DECISION >/dev/null
C=$(B read --store "$ST" | awk '$1=="PersonalMemoryCandidate"{print $2}')
echo "已存成提案（還不是記憶）"

line; echo "第 3 步　查核這筆提案"
B promote verify --store "$ST" --candidate "$C" | tee "$D/v.out"
R=$(awk '$1=="receipt"{print $2}' "$D/v.out")
echo "（查的是證據支撐解析得不得到，不是內容真不真。）"

line; echo "第 4 步　它把要採納的內容攤給你看，然後問你"
B promote ask --store "$ST" --candidate "$C" --receipt "$R"

line; echo "★ 換你回答。同意就打「好，收進來」；不同意打「不要」。"
printf '你的回答： '
read -r ANS1
[ -n "$ANS1" ] || ANS1="（沒有回答）"

if [ "$ANS1" = "不要" ] || [ "$ANS1" = "（沒有回答）" ]; then
  B promote decline --store "$ST" --candidate "$C" --receipt "$R" --answer "$ANS1"
  echo
  echo "你沒有同意，所以它保留為提案。資料庫裡的記憶筆數："
  RUN -e 'require "sqlite3"
    n=SQLite3::Database.new(ARGV[0],readonly:true)
        .execute("select count(*) from memory_rows where kind=?",["PersonalMemoryRecord"]).first[0]
    puts "  #{n} 筆（應該是 0）"' "$ST"
  echo
  echo "想走完整條鏈的話再跑一次這支腳本，這次回答「好，收進來」。"
  exit 0
fi

B promote accept --store "$ST" --candidate "$C" --receipt "$R" --answer "$ANS1"

line; echo "第 5 步　叫出來"
B recall --store "$ST" --intent "WAL 備份"

line; echo "第 6 步　問不相關的，它應該什麼都不給"
B recall --store "$ST" --intent "量子編織"

line; echo "第 7 步　假設這筆記錯了，提出作廢"
REC=$(B read --store "$ST" | awk '$1=="PersonalMemoryRecord"{print $2}')
cat > "$D/ev.rb" <<'RUBY'
require "sqlite3"; require "json"
db = SQLite3::Database.new(ARGV[0], readonly: true)
puts JSON.parse(db.execute(
  "select resource_json from memory_rows where kind=? limit 1",
  ["MemorySupportLink"]).first[0])["evidence_ref"]
RUBY
EV=$(RUN "$D/ev.rb" "$ST")
B correct propose --store "$ST" --record "$REC" --kind INVALIDATE --evidence "$EV" >/dev/null
P=$(B read --store "$ST" | awk '$1=="MemoryCorrectionProposal"{print $2}')
B correct verify --store "$ST" --proposal "$P" | tee "$D/cv.out" | head -1
CR=$(awk '$1=="receipt"{print $2}' "$D/cv.out")

line; echo "第 8 步　更正也要問你"
B correct ask --store "$ST" --proposal "$P" --receipt "$CR"

line; echo "★ 換你回答。同意作廢就打「對，這筆記錯了」；不要就打「不要」。"
printf '你的回答： '
read -r ANS2
[ -n "$ANS2" ] || ANS2="不要"

if [ "$ANS2" = "不要" ]; then
  echo
  echo "你沒有同意作廢，所以那筆記憶還在。叫一次看看："
  B recall --store "$ST" --intent "WAL 備份" | head -1
  echo
  echo "（更正跟存進去一樣，沒有你同意就不會生效。）"
  exit 0
fi

B correct apply --store "$ST" --proposal "$P" --receipt "$CR" --answer "$ANS2"

line; echo "第 9 步　作廢後叫不出來了，但紀錄還在"
B recall --store "$ST" --intent "WAL 備份" | head -1
RUN -e 'require "sqlite3"
  SQLite3::Database.new(ARGV[0], readonly: true)
    .execute("select kind, count(*) from memory_rows group by kind order by kind")
    .each { |k, n| puts "  #{k} = #{n}" }' "$ST"
echo "  ↑ PersonalMemoryRecord 還在，沒有被刪掉"

line; echo "第 10 步　驗收要的四樣東西，全部從資料庫撈出來"
cat > "$D/show.rb" <<'RUBY'
require "sqlite3"; require "json"
db = SQLite3::Database.new(ARGV[0], readonly: true)
all = ->(k) { db.execute("select resource_json from memory_rows where kind=?", [k])
                .map { |r| JSON.parse(r[0]) } }
rec = all.("PersonalMemoryRecord").first
puts "① 記憶內容    #{rec.dig("content", "statement_or_structured_content").lines.first.strip}"
puts "   列上狀態    #{rec["record_status"]}　（建立當時的事實，現況看④）"
v = all.("VerificationReceipt").find { |x| x["receipt_id"] == rec["governance"]["verification_receipt_ref"] }
puts "② 查核        #{v["verification_status"]}，#{v["checks"].size} 條檢查"
a = all.("AcceptanceReceipt").find { |x| x["acceptance_ref"] == rec["governance"]["personal_acceptance_ref"] }
puts "③ 你的同意    #{a["decision"]} / 由 #{a["decided_by"]} 決定"
puts "   你說的話    #{a["answer"]}"
puts "   它問你的    #{a["question"][0, 42]}…"
s = all.("MemorySupersessionReceipt").first
puts "④ 更正        #{s["correction_kind"]} → #{s["resulting_record_status"]}"
puts "   舊的紀錄    #{s["old_record_ref"] == rec["record_id"] ? "仍指向同一筆，沒被刪掉" : "對不上"}"
RUBY
RUN "$D/show.rb" "$ST"

line; echo "第 11 步　清單顯示的是現況，不是建立時的狀態"
B inbox list --store "$ST" | head -6

line
echo "驗收結束。沙箱已清掉，你的家目錄、排程、殘留的空資料庫全程沒被碰。"
echo
echo "把上面第 10 步那四行貼給 CC 就可以結案了。"
