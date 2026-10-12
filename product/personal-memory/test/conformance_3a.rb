# frozen_string_literal: true
#
# 切片 3a conformance：對**實物**驗收。
#
# Owner 裁決：「該拒絕的寫入，要在落地前就被同一套治理邏輯拒絕；操作紀錄是
# 證據，不是事後替代保護。」因此每一條被拒絕的寫入，這裡都直接查**實際資料表**
# 確認那一筆根本不存在，而不是只看 runtime 回報了什麼。
#
# 另依裁決，驗收不得只驗自己產出的 journal，必須另以：
#   - 實際資料庫讀回（SELECT）
#   - rollback 實測
#   - 重啟後持久化（關閉連線、重新開啟）
# 三者確認。journal 通過切片 1 validator 只是最後一項附加證據。

require "tmpdir"
require "open3"
require "shellwords"
require "ripper"
require "json"
require "set"
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "omos/version_guard"
require "omos/review_ledger"
require "omos/interview"
OMOS::VersionGuard.assert!
require "omos/runtime"
require_relative "support"

C = Support::Checks.new("3a conformance")
F = Support::Fixtures

L1 = F.link_id("b1")
L2 = F.link_id("b2")
L3 = F.link_id("b3")
R1 = F.record_id("01")
R2 = F.record_id("02")
R3 = F.record_id("03")
CLI = OMOS::Runtime::SURFACES[:cli]

# Runtime 的原始碼 = runtime.rb **加上** runtime/ 底下所有切片。
#
# 重構把方法搬進 runtime/*_slice.rb 之後，只讀 runtime.rb 的原始碼斷言會對搬走的
# 程式碼**變盲**：否定式的（「舊錯碼不得出現」「不得引用 oracle」）照樣 PASS，
# 而違規的程式碼其實躲在切片裡。用 glob 讀，新增切片自動納入、不必記得改清單。
RUNTIME_FILES = ["lib/omos/runtime.rb",
                 *Dir[File.join(OMOS::Contract::ARTIFACT_ROOT, "lib/omos/runtime/*.rb")]
                    .sort.map { |f| f.sub("#{OMOS::Contract::ARTIFACT_ROOT}/", "") }].freeze
RUNTIME_SRC = lambda do
  RUNTIME_FILES.map { |f| File.read(File.join(OMOS::Contract::ARTIFACT_ROOT, f)) }.join("\n")
end


Dir.mktmpdir("omos-3a") do |dir|
  path = File.join(dir, "personal.db")
  rt = OMOS::Runtime.open(path)
  store = rt.store
  # 關帳 gate：這個檔案裡的既有關帳檢查都走 `rt`，統一注入一個會確認的 double。
  # 專屬的 C1～C7 另外開自己的 runtime 與 double。
  rt.presence = Support::PresenceDouble.new

  # --- 環境與 schema ---
  C.check("SQLite 版本（產品連線）", store.sqlite_version,
        store.version_at_least?(store.sqlite_version, OMOS::Store::WAL_RESET_FIX))
  C.check("journal_mode 實際為 WAL", store.journal_mode, store.journal_mode.to_s.casecmp("wal").zero?)
  C.check("schema_version 由 migration 鏈產生", store.schema_version, store.schema_version == "0.1.0")
  C.check("migration receipt 已寫入", store.migration_receipts.size, store.migration_receipts.size == 1)

  # --- A1：generic write **不得**建立 PersonalMemoryRecord ---
  #
  # 這一條退休了原本的「正常寫入」正例。修正前它是綠的，而且 record_body 填的
  # verification_receipt_ref / personal_acceptance_ref 是憑空字串、寫入前也
  # 沒有建立任何 Candidate——evaluator 只做 present? 不解析。那條路徑等於讓
  # 任何呼叫端自己宣告「已驗證、已接受」。
  rt.write_row(kind: "MemorySupportLink", resource: F.link_body(L1, R1), idempotency_key: "k-l1", surface: CLI)
  # Owner 裁決 2026-10-01（選項 A ＋形狀修正）：**所有** Record 建立一律回
  # PMR_RECORD_MATERIALIZATION_UNAVAILABLE。不區分「入口用錯」與「功能不
  # 存在」——區分會暗示其中一條路走得通。
  #
  # 上一版有一條「合法路徑（materializer 專用入口）仍要能寫進去」的正例。
  # 那條已退休：`write_row_via` ＋ `MATERIALIZER_VIA` 是一個沒有 consumer
  # 的 seam，它讓 Record 寫得進去，而 receipt 只被 present? 檢查，等於任何
  # 呼叫端都能自己宣告「已驗證、已接受」。整個 seam 已移除。
  C.expect_rejected("generic write 不得建立 PersonalMemoryRecord",
                    OMOS::Runtime::RECORD_UNAVAILABLE, store) do
    rt.write_row(kind: "PersonalMemoryRecord",
                 resource: F.record_body(R1, L1,
                                         verification_receipt: F::FORGED_VERIFICATION_RECEIPT,
                                         acceptance_receipt: F::FORGED_ACCEPTANCE_RECEIPT),
                 idempotency_key: "k-1", surface: CLI)
  end
  C.expect_rejected("materialize_record 入口本身也一律拒絕（沒有 materializer）",
                    OMOS::Runtime::RECORD_UNAVAILABLE, store) do
    rt.materialize_record(kind: "PersonalMemoryRecord", resource: {}, idempotency_key: "k-x",
                          surface: CLI)
  end
  # review P1：`write_row_unchecked` 是 public 且原本沒有 guard，外部呼叫端
  # 可直接繞過上面兩條路寫進偽造 Record（實測落地成功）。
  C.expect_rejected("write_row_unchecked 直接呼叫也一律拒絕（最深入口）",
                    OMOS::Runtime::RECORD_UNAVAILABLE, store) do
    rt.write_row_unchecked(kind: "PersonalMemoryRecord",
                           resource: F.record_body(R2, L1,
                                                   verification_receipt: F::FORGED_VERIFICATION_RECEIPT,
                                                   acceptance_receipt: F::FORGED_ACCEPTANCE_RECEIPT),
                           idempotency_key: "k-unchecked", surface: CLI)
  end

  # **結構性斷言**：不是逐一列舉我記得的入口，而是從程式碼枚舉。
  # 第四個收 kind: 的 public method 出現時，這條會自動轉紅。
  #
  # `(true)` 而不是 `(false)`：重構把方法搬進 module 再 include 時，`(false)`
  # 只看直接定義在 Runtime 上的方法，會漏掉搬走的——枚舉歸零、leaked 變空、
  # 檢查照樣 PASS，而防護已經不覆蓋任何東西。`(true)` 會多掃進 Object 的方法，
  # 但它們沒有 `kind:` 參數，被下面的 select 濾掉（見重構卡 S0 的實測）。
  kind_entries = OMOS::Runtime.public_instance_methods(true).select do |m|
    OMOS::Runtime.instance_method(m).parameters
                 .any? { |t, name| %i[key keyreq].include?(t) && name == :kind }
  end.sort
  leaked = kind_entries.reject do |m|
    begin
      rt.public_send(m, kind: "PersonalMemoryRecord", resource: {},
                     idempotency_key: "k-enum-#{m}", surface: CLI)
      false
    rescue OMOS::Runtime::Rejected => e
      e.code == OMOS::Runtime::RECORD_UNAVAILABLE
    rescue StandardError
      false
    end
  end
  C.check("Runtime 每個收 kind: 的 public method 都拒絕 Record（枚舉，非列舉）",
          "入口=#{kind_entries.inspect} 漏的=#{leaked.inspect}",
          !kind_entries.empty? && leaked.empty?)

  # 下限：目前有 write_row／write_row_unchecked 兩個。**只擋靜默歸零或少一個**，
  # 不證明清單完整（固定數量只證明沒少）。入口多了不會紅；少了才紅。
  C.check("收 kind: 的入口至少 2 個（防搬走後枚舉靜默歸零）",
          kind_entries.inspect,
          kind_entries.size >= 2)

  # 同一個病的另一個樣子：原始碼斷言只讀 runtime.rb，搬走的程式碼就看不見。
  # 這條只擋「helper 退化成只讀 runtime.rb」，不證明切片清單完整（glob 負責完整）。
  C.check("runtime 原始碼斷言涵蓋所有切片檔（防只讀 runtime.rb 而變盲）",
          RUNTIME_FILES.inspect,
          RUNTIME_FILES.size >= 3 &&
            RUNTIME_FILES.include?("lib/omos/runtime/correction_slice.rb") &&
            RUNTIME_FILES.include?("lib/omos/runtime/acceptance_slice.rb") &&
            RUNTIME_FILES.include?("lib/omos/runtime/verification_slice.rb") &&
            RUNTIME_FILES.include?("lib/omos/runtime/closeout_slice.rb"))

  C.check("Record 整個寫不進去：資料表裡沒有任何 PersonalMemoryRecord",
          store.db.get_first_value(
            "SELECT COUNT(*) FROM memory_rows WHERE kind = 'PersonalMemoryRecord'"
          ).to_s,
          store.db.get_first_value(
            "SELECT COUNT(*) FROM memory_rows WHERE kind = 'PersonalMemoryRecord'"
          ).zero?)
  # 舊 seam 真的不存在了，不是改名或留著沒接。
  C.check("write_row_via／MATERIALIZER_VIA 已從產品碼移除（不是留著沒接）",
          [rt.respond_to?(:write_row_via),
           OMOS::Runtime.const_defined?(:MATERIALIZER_VIA)].inspect,
          !rt.respond_to?(:write_row_via) &&
          !OMOS::Runtime.const_defined?(:MATERIALIZER_VIA))

  # A1 的結構面：**產品碼裡不得有第三個 Record 寫入點。**
  #
  # 上面兩條證明閘門現在擋得住；這一條守的是**未來**——有人為了方便在別的地方
  # 再開一條 write_row_via，閘門就等於沒有。
  # **用 Ripper 的真 AST，不自己寫簡化版 parser。**
  #
  # 演進：整檔豁免（被 runtime.rb 內的第二個 public method 繞過）
  #   → 逐行追 `def`（被 `define_method` 繞過，而且不在 `end` 重設 current）
  #   → 現在：Ripper AST。
  #
  # 前兩版都是「把掃描器寫得更聰明」，而那正是會被下一個語法形式再繞過一次的
  # 形狀。改用 Ruby 自己的 parser 之後，`def`／`define_method`／
  # `define_singleton_method`／頂層呼叫都走同一條判定。
  require "ripper"

  allowed_callers = {
    "omos/runtime.rb" => %w[write_row write_row_via],
    "omos/materializer.rb" => :any
  }

  # 從 Ripper 的 sexp 走下去，記住目前所在的 method 名稱，收集對受保護方法的
  # 呼叫。`define_method(:x) { }` 與 `def x` 都會被認成「目前在 x 裡」。
  protected_calls = lambda do |node, current, out|
    return unless node.is_a?(Array)

    case node[0]
    when :def, :defs
      name_node = node[0] == :def ? node[1] : node[3]
      name = name_node.is_a?(Array) && name_node[0] == :@ident ? name_node[1] : nil
      node[1..].each { |n| protected_calls.call(n, name || current, out) }
      return
    when :method_add_block
      call = node[1]
      if call.is_a?(Array) && %i[method_add_arg command].include?(call[0])
        ident = call.flatten.each_cons(2).find { |a, _| a == :@ident }
        sym = call.flatten.each_cons(2).find { |a, _| a == :@label || a == :@const }
        name = nil
        flat = call.flatten
        if flat.include?("define_method") || flat.include?("define_singleton_method")
          i = flat.index { |x| x.is_a?(String) && x.start_with?(":") }
          name = i ? flat[i].delete_prefix(":") : nil
          name ||= begin
            j = flat.each_index.find { |k| flat[k] == :@ident && flat[k + 1] != "define_method" &&
                                           flat[k + 1] != "define_singleton_method" }
            j ? flat[j + 1] : nil
          end
        end
        _ = [ident, sym]
        node[1..].each { |n| protected_calls.call(n, name || current, out) }
        return
      end
    when :@ident
      out << [node[1], current, node[2][0]] if %w[write_row_unchecked write_row_via].include?(node[1])
      return
    end
    node.each { |n| protected_calls.call(n, current, out) }
  end

  lib_root = File.join(OMOS::Contract::ARTIFACT_ROOT, "lib")
  offenders = Dir[File.join(lib_root, "**/*.rb")].flat_map do |file|
    rel = file.sub("#{lib_root}/", "")
    allowed = allowed_callers[rel]
    next [] if allowed == :any

    found = []
    protected_calls.call(Ripper.sexp(File.read(file)), nil, found)
    found.filter_map do |callee, caller_name, line|
      # 方法定義自己不算呼叫
      next if %w[write_row_unchecked write_row_via].include?(caller_name) &&
              caller_name == callee
      next if allowed.is_a?(Array) && allowed.include?(caller_name)

      "#{rel}:#{line}（#{caller_name || "頂層"} → #{callee}）"
    end
  end
  C.check("只有已知的入口能呼叫 write_row_unchecked／write_row_via（Ripper AST，非正規式）",
          offenders.inspect, offenders.empty?)
  # 錯碼是對外契約的一部分，不得被改掉。Owner 裁決後統一成
  # PMR_RECORD_MATERIALIZATION_UNAVAILABLE——**不區分「入口用錯」與
  # 「功能不存在」**，因為區分會暗示其中一條路走得通。
  # **釘字面值**，不是引用常數。引用常數的話，把常數的值改掉所有檢查會
  # 跟著移動而不轉紅（本輪變異 N4 當場證實）。錯碼是對外契約，Host 與
  # 使用者看到的是這個字串。
  C.check("Record 拒絕錯碼的字面值鎖定為 PMR_RECORD_MATERIALIZATION_UNAVAILABLE",
          OMOS::Runtime::RECORD_UNAVAILABLE,
          OMOS::Runtime::RECORD_UNAVAILABLE == "PMR_RECORD_MATERIALIZATION_UNAVAILABLE")

  C.check("Record 的拒絕錯碼不得被改掉（對外契約）",
          RUNTIME_SRC.call
              .include?(OMOS::Runtime::RECORD_UNAVAILABLE).to_s,
          RUNTIME_SRC.call
              .include?(OMOS::Runtime::RECORD_UNAVAILABLE))
  C.check("舊錯碼 PMR_RECORD_REQUIRES_MATERIALIZER 已不再使用（不留兩套語彙）",
          RUNTIME_SRC.call
              .include?("PMR_RECORD_REQUIRES_MATERIALIZER").to_s,
          !RUNTIME_SRC.call
               .include?("PMR_RECORD_REQUIRES_MATERIALIZER"))

  # 偽造 receipt 這條路現在走不通——**但不是因為 receipt 被解析了**。
  #
  # Owner 裁決 2026-10-01：Record 建立一律 fail closed。所以偽造走不通的原因
  # 是「Record 整個建不出來」，**不是**「receipt 驗過了」。
  #
  # evaluator 第 227／228／247／248 行**仍然只做 `present?`**，不解析。
  # receipt resolver 與 materializer 都**尚未實作**——那是 DEFERRED 事實
  # （見 DEFERRED 卡 D6），不是「有保護但成功路徑未驗證」。
  # A5＋A3＋A4 一起落地時，這兩條要換成真正的解析正例與反例。
  r_forge = "urn:omos:personal-memory:record:01900000-0000-7000-8000-0000000000f1"
  l_forge = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000f2"
  rt.write_row(kind: "MemorySupportLink", resource: F.link_body(l_forge, r_forge),
               idempotency_key: "k-l-forge", surface: CLI)
  forged_result = begin
    rt.write_row(kind: "PersonalMemoryRecord",
                 resource: F.record_body(r_forge, l_forge,
                                         verification_receipt: "urn:omos:verification-receipt:總之我編的",
                                         acceptance_receipt: "urn:omos:personal-acceptance:也是我編的"),
                 idempotency_key: "k-forged", surface: CLI)
    "ACCEPTED"
  rescue OMOS::Runtime::Rejected => e
    e.message.to_s[0, 90]
  end
  # review P2：把 permissive defaults 加回去時要轉紅。
  # 省略 keyword 必須 ArgumentError——那是「不得有預設就能成功的 fixture」
  # 這條規則的機械鎖。
  missing_kw = begin
    F.record_body(R3, L3)
    "沒有炸"
  rescue ArgumentError => e
    e.message[0, 60]
  end
  C.check("record_body 省略 receipt keyword 必須 ArgumentError（不得有 permissive 預設）",
          missing_kw, missing_kw.include?("missing keyword"))

  C.check("偽造 receipt 走不通，原因是 Record 建立不可用（不是 receipt 被解析）",
          forged_result, forged_result.include?(OMOS::Runtime::RECORD_UNAVAILABLE))
  C.check("【DEFERRED D6：receipt resolver 未實作】evaluator 對 receipt 仍只做 present? 不解析",
          File.read(File.join(OMOS::Contract::ARTIFACT_ROOT,
                              "governance/scripts/lib/personal_memory_resource_evaluator.rb"))
              .scan(/present\?\(governance\["(?:verification_receipt_ref|personal_acceptance_ref)"\]\)/).size.to_s,
          File.read(File.join(OMOS::Contract::ARTIFACT_ROOT,
                              "governance/scripts/lib/personal_memory_resource_evaluator.rb"))
              .scan(/present\?\(governance\["(?:verification_receipt_ref|personal_acceptance_ref)"\]\)/).size == 4)

  # --- bounded projection（卡 R1～R6）---------------------------------
  #
  # 這一組**不**宣稱 database-level row authorization，也不宣稱「不可讀的列
  # 連內容都不取」——那是 A-seam v1 的假宣稱。這裡驗的是取出後的 tuple
  # projection，以及 identity 不得由模型填寫。
  mcp = OMOS::Runtime::SURFACES[:mcp]
  mcp_binding = { "executor_ref" => "Claude Code", "executor_session_ref" => "s-proj",
                  "cwd" => dir, "project_ref" => "urn:omos:project:omos",
                  "effective_scope" => "SELF_ONLY" }
  me = { "employee_owner_ref" => F::EMP, "tenant_id" => F::TENANT }

  # R1 同 owner ＋同 tenant → 取得內容
  mine = rt.read_rows_projected(surface: mcp, identity: me, binding: mcp_binding)
  C.check("R1 同 owner＋同 tenant 取得內容（含 resource，不只 kind／row_id）",
          "#{mine.size} 列／first keys=#{mine.first&.keys&.sort&.inspect}",
          !mine.empty? && mine.all? { |r| r[:resource].is_a?(Hash) && !r[:resource].empty? })

  # R2 不同 owner → 不回
  other_owner = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000f1"
  rt.write_row(kind: "MemorySupportLink",
               resource: F.link_body(other_owner,
                                     "urn:omos:personal-memory:record:01900000-0000-7000-8000-0000000000f2")
                          .merge("employee_owner_ref" => "urn:omos:employee:someone-else"),
               idempotency_key: "k-otherowner", surface: CLI)
  C.check("R2 不同 owner 的列不回",
          rt.read_rows_projected(surface: mcp, identity: me, binding: mcp_binding)
            .map { |r| r[:row_id] }.include?(other_owner).to_s,
          !rt.read_rows_projected(surface: mcp, identity: me, binding: mcp_binding)
             .map { |r| r[:row_id] }.include?(other_owner))

  # R3 同 owner、不同 tenant → 不回
  other_tenant = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000f3"
  rt.write_row(kind: "MemorySupportLink",
               resource: F.link_body(other_tenant,
                                     "urn:omos:personal-memory:record:01900000-0000-7000-8000-0000000000f4")
                          .merge("tenant_id" => "tenant-B"),
               idempotency_key: "k-othertenant", surface: CLI)
  C.check("R3 同 owner 但不同 tenant 的列不回（tuple 不可拆）",
          rt.read_rows_projected(surface: mcp, identity: me, binding: mcp_binding)
            .map { |r| r[:row_id] }.include?(other_tenant).to_s,
          !rt.read_rows_projected(surface: mcp, identity: me, binding: mcp_binding)
             .map { |r| r[:row_id] }.include?(other_tenant))

  # 缺欄位的列一律不回（fail closed）。
  #
  # 這兩條是 M4 變異的觀測點：沒有它們，把 `return false` 改成 `return true`
  # 不會轉紅，因為樹上沒有這種列可以觀測。
  #
  # **在獨立的 store 做**：這裡要繞過 write_row 直接插入畸形列，
  # 插進主 store 會污染後面走 evaluator 的檢查。
  Dir.mktmpdir("omos-3a-failclosed") do |bad_dir|
    bad_rt = OMOS::Runtime.open(File.join(bad_dir, "bad.db"))
    bad_db = bad_rt.store.send(:instance_variable_get, :@db)
    ins = lambda do |row_id, json|
      bad_db.execute(
        "INSERT INTO memory_rows (row_id, kind, idempotency_key, supersedes_ref, canonical, " \
        "resource_json, created_at) VALUES (?,?,?,?,?,?,?)",
        [row_id, "MemorySupportLink", "k-#{row_id[-4..]}", nil, "x", json,
         "2026-10-01T00:00:00Z"]
      )
    end
    noid = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000f5"
    nonhash = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000f6"
    good = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000f7"
    ins.call(noid, JSON.generate({ "link_id" => noid }))
    ins.call(nonhash, "[]")
    ins.call(good, JSON.generate({ "link_id" => good, "employee_owner_ref" => F::EMP,
                                   "tenant_id" => F::TENANT }))

    got = lambda do
      bad_rt.read_rows_projected(surface: mcp, identity: me,
                                 binding: mcp_binding).map { |r| r[:row_id] }
    end
    C.check("沒宣告 owner／tenant 的列不回（fail closed，不是屬於任何人）",
            got.call.include?(noid).to_s, !got.call.include?(noid))
    C.check("resource 不是物件的列不回（JSON 陣列／null 也要 fail closed）",
            got.call.include?(nonhash).to_s, !got.call.include?(nonhash))
    # 對照組：同一個 store 裡合法的列要回得出來，證明上面兩條不是因為
    # 整個讀取壞掉才過。
    C.check("同一 store 裡 tuple 相符的列仍回得出來（對照組）",
            got.call.inspect[0, 60], got.call == [good])
  end

  # R4 identity 任一欄缺漏 → 拒絕
  [["employee_owner_ref", { "tenant_id" => F::TENANT }],
   ["tenant_id", { "employee_owner_ref" => F::EMP }],
   ["兩欄皆空", {}]].each do |label, partial|
    C.expect_rejected("R4 identity 缺 #{label} 即拒絕（不得匿名讀取）",
                      "PMR_READ_IDENTITY_INCOMPLETE", store) do
      rt.read_rows_projected(surface: mcp, identity: partial, binding: mcp_binding)
    end
  end
  C.expect_rejected("R4 identity 不是 Hash 即拒絕",
                    "PMR_READ_IDENTITY_MISSING", store) do
    rt.read_rows_projected(surface: mcp, identity: nil, binding: mcp_binding)
  end
  C.expect_rejected("R4 identity 欄位是空白字串即拒絕（不得用空字串當身分）",
                    "PMR_READ_IDENTITY_INCOMPLETE", store) do
    rt.read_rows_projected(surface: mcp, identity: me.merge("tenant_id" => "   "),
                           binding: mcp_binding)
  end

  # R5 MCP schema 不得暴露 owner／tenant
  require "omos/mcp_server"
  read_schema = OMOS::MCPServer::ReadTool.input_schema.to_h
  schema_props = (read_schema[:properties] || read_schema["properties"] || {}).keys.map(&:to_s)
  C.check("R5 ReadTool schema 不暴露 owner／tenant（模型不得自填身分）",
          schema_props.inspect,
          schema_props.none? { |k| k.include?("owner") || k.include?("tenant") })
  # 所有 tool 一起看，不只 ReadTool——身分不得從任何 tool 參數進來
  all_props = OMOS::MCPServer::TOOLS.flat_map do |t|
    h = t.input_schema.to_h
    (h[:properties] || h["properties"] || {}).keys.map(&:to_s)
  end
  C.check("R5 所有 MCP tool 的參數都不含 owner／tenant",
          all_props.inspect,
          all_props.none? { |k| k.include?("owner") || k.include?("tenant") })
  # mcp_server.rb 不得自己重做 tuple filter（那會是第二份 authority）。
  #
  # **第一版把「不得自己比對」寫成了「不得提到」** ——禁止這兩個字串出現在
  # mcp_server.rb。那會擋住 B2：capture 必須把 owner_ref／tenant_id 當參數
  # 傳給 `Inbox.import_source`（值取自 install receipt），**傳遞不是比對**。
  #
  # 真正的不變量是兩條：
  #   · 不得**比對**這兩個欄位（那是 Runtime 的職責）
  #   · 不得把 Runtime 回來的 rows **再過濾一次**
  mcp_src = File.read(File.join(__dir__, "..", "lib", "omos", "mcp_server.rb"))
  # ⚠️ 「mcp_server.rb 不得比對 identity 欄位」**已撤除，原始碼層驗不到。**
  #
  # 三次都用同一個形狀被繞過，第四次連 false positive 也出來了：
  #
  #   正規式只抓 ==                     → eql?／casecmp／case-when 繞過
  #   Ripper ＋ 運算子清單                → `=~` 繞過
  #   反向判定（只允許單純讀取）           → 同時壞在兩邊：
  #       false negative：`identity[%w[tenant id].join("_")] == "x"`
  #                       動態組 key，沒有字面值可以起步
  #       false positive：掃整個 `define_singleton_method(:call)`，
  #                       把 B2 合法傳遞旁邊的 binding guard、profile 驗證、
  #                       rescue 都當成違規（B2 實測 3a 118/119）
  #
  # **根因**：「有沒有比對某個欄位」要正確回答需要資料流分析，不是語法分析。
  # 原始碼層斷言做不到，而一個同時漏報又誤殺的斷言比沒有更糟——
  # 它給假的信心，又卡住別人的工作。
  #
  # 依 hard-stop 規則**不再做第四版掃描器**。這條保護的去留由 Owner 裁決：
  # 見 CARD-R5-IDENTITY-COMPARISON-GATE-20261002。
  #
  # **留下來的是真的驗得到的那一條**（下面那條）：Runtime 回來的 rows
  # 不得被再過濾一次。那個有明確的語法形狀、沒有 false positive，
  # 而且就是「第二份 authority」實際會長的樣子（變異 M8 仍 RED）。

  refilter = mcp_src.scan(/\brows\s*=\s*rows\b|\brows\.(?:select|reject|filter)\b/)
  C.check("R5 mcp_server.rb 不得把 Runtime 回來的 rows 再過濾一次",
          refilter.uniq.inspect, refilter.empty?)

  # R1 的 MCP 端觀測點。**上一版只驗 Runtime seam，所以把 ReadTool 的回覆
  # 改成不含 resource 仍然全綠**（M9 假綠）。這裡直接讀 tool 的實際回覆。
  OMOS::MCPServer.runtime = rt
  OMOS::MCPServer.binding = mcp_binding
  OMOS::MCPServer.identity = me
  read_reply = JSON.parse(OMOS::MCPServer::ReadTool.call.content.first[:text])
  C.check("R1 ReadTool 的實際回覆含 resource 內容（不只 kind／row_id）",
          "#{read_reply.size} 列／keys=#{read_reply.first&.keys&.sort&.inspect}",
          !read_reply.empty? &&
          read_reply.all? { |r| r["resource"].is_a?(Hash) && !r["resource"].empty? })
  C.check("R1 ReadTool 回覆裡沒有別人的列（tuple projection 走到 MCP 端）",
          read_reply.map { |r| r["row_id"] }.include?(other_owner).to_s,
          read_reply.map { |r| r["row_id"] }.none? { |i| [other_owner, other_tenant].include?(i) })
  # 沒有 identity 就不讀，不得降級成讀全部
  OMOS::MCPServer.identity = nil
  no_id_reply = JSON.parse(OMOS::MCPServer::ReadTool.call.content.first[:text])
  C.check("沒有 install identity 時 ReadTool 明確拒絕（不降級成讀全部）",
          no_id_reply["code"].to_s,
          no_id_reply["code"] == "MCP_MISSING_INSTALL_IDENTITY")
  OMOS::MCPServer.identity = me

  # 真的走過既有 read_rows——以 journal 增量觀測，不是看原始碼長相。
  reads_before = store.journal.count { |r| r[2] == "STORE_READ" }
  rt.read_rows_projected(surface: mcp, identity: me, binding: mcp_binding)
  reads_after = store.journal.count { |r| r[2] == "STORE_READ" }
  C.check("合法 projected read 留下一筆 STORE_READ（證明真的走過 read_rows）",
          "#{reads_before} → #{reads_after}", reads_after == reads_before + 1)

  # 非法呼叫不得留下 STORE_READ：沒有真的讀成功的事不該進 journal。
  before_bad = store.journal.count { |r| r[2] == "STORE_READ" }
  [[-> { rt.read_rows_projected(surface: "REMOTE_HTTP", identity: me, binding: mcp_binding) },
    "非法 surface"],
   [-> { rt.read_rows_projected(surface: mcp, identity: me, binding: nil) }, "缺 binding"],
   [-> { rt.read_rows_projected(surface: mcp, identity: {}, binding: mcp_binding) },
    "identity 缺漏"]].each do |fn, label|
    begin
      fn.call
    rescue OMOS::Runtime::Rejected
      nil
    end
  end
  after_bad = store.journal.count { |r| r[2] == "STORE_READ" }
  C.check("被拒絕的 projected read 不留 STORE_READ（三種拒絕各一次）",
          "#{before_bad} → #{after_bad}", after_bad == before_bad)

  # R6 非法 surface／binding 仍由既有授權拒絕
  C.expect_rejected("R6 非法 surface 仍被既有授權拒絕", "PMR_SURFACE_NOT_IN_CLOSED_ENUM", store) do
    rt.read_rows_projected(surface: "REMOTE_HTTP", identity: me, binding: mcp_binding)
  end
  C.expect_rejected("R6 缺 binding 仍被既有授權拒絕", "PMR_MCP_OPERATION_MISSING_HOST_BINDING", store) do
    rt.read_rows_projected(surface: mcp, identity: me, binding: nil)
  end

  # --- B2 接點：capture 前授權 ＋ 共用 capture source ---
  #
  # 這兩個接點是 B2 的前置（切分文件 §4.6）。B 線不得自己造授權邏輯，
  # 那會是第二份 authority。
  #
  # **授權必須在 capture 之前。** 原本的順序是驗身分 → EvidenceSnapshot
  # .capture（內容落磁碟）→ write_row（第一次 authorize!），也就是授權發生在
  # 內容已經被快照之後。以**磁碟上有沒有留下 snapshot** 觀測，不看原始碼長相。
  Dir.mktmpdir("omos-3a-capture") do |cap_dir|
    cap_store = File.join(cap_dir, "cap.db")
    cap_rt = OMOS::Runtime.open(cap_store)
    note = File.join(cap_dir, "note.md")
    File.write(note, "# 決策

改用 WAL。
")
    snap_root = -> { OMOS::EvidenceSnapshot.root(cap_store) }
    snap_count = -> { Dir.exist?(snap_root.call) ? Dir.children(snap_root.call).size : 0 }

    # 授權失敗時：連 snapshot 都不該留下
    before_snap = snap_count.call
    cap_refused = begin
      OMOS::Inbox.import(cap_rt, cap_store, note, memory_kind: "DECISION",
                         owner_ref: F::EMP, tenant_id: F::TENANT,
                         surface: "HTTP_TUNNEL")
      "沒擋"
    rescue OMOS::Runtime::Rejected => e
      e.code
    end
    C.check("capture 前授權：非法 surface 被拒", cap_refused,
            cap_refused == "PMR_SURFACE_FORBIDDEN")
    C.check("capture 前授權：被拒時磁碟上沒有留下 evidence snapshot",
            "#{before_snap} → #{snap_count.call}", snap_count.call == before_snap)

    # CLI 宣稱 binding 也要在 capture 前擋掉
    cap_refused2 = begin
      OMOS::Inbox.import(cap_rt, cap_store, note, memory_kind: "DECISION",
                         owner_ref: F::EMP, tenant_id: F::TENANT,
                         surface: CLI, binding: { "executor_ref" => "Codex" })
      "沒擋"
    rescue OMOS::Runtime::Rejected => e
      e.code
    end
    C.check("capture 前授權：CLI 宣稱 binding 被拒", cap_refused2,
            cap_refused2 == "PMR_CLI_OPERATION_CLAIMS_HOST_BINDING")
    C.check("capture 前授權：CLI 宣稱 binding 被拒時也沒有 snapshot",
            snap_count.call.to_s, snap_count.call == before_snap)

    # 合法路徑仍然走得通（對照組：上面兩條不是因為整條路壞掉才過）
    ok = OMOS::Inbox.import(cap_rt, cap_store, note, memory_kind: "DECISION",
                            owner_ref: F::EMP, tenant_id: F::TENANT, surface: CLI)
    C.check("capture 前授權：合法 CLI import 仍然成功（對照組）",
            ok.is_a?(Hash) ? ok.keys.sort.inspect : ok.to_s,
            snap_count.call == before_snap + 1)

    # 共用 capture source：文字與檔案走同一條路
    text_src = OMOS::CaptureSource::Build.from_text(
      "# 文字來源

由 MCP 送進來。
", profile: "MARKDOWN_TEXT_V1",
      provenance: { "executor_ref" => "Claude Code", "executor_session_ref" => "s-cap" }
    )
    text_result = OMOS::Inbox.import_source(
      cap_rt, cap_store, text_src, memory_kind: "DECISION",
      owner_ref: F::EMP, tenant_id: F::TENANT, surface: OMOS::Runtime::SURFACES[:mcp],
      binding: mcp_binding
    )
    C.check("共用 capture source：文字來源建得出 Candidate（與檔案同一條路）",
            text_result.is_a?(Hash) ? text_result[:candidate_id].to_s[0, 46] : text_result.to_s,
            text_result.is_a?(Hash) && text_result[:candidate_id].to_s.start_with?(
              "urn:omos:personal-memory:candidate:"
            ))
    env_dir = Dir.children(snap_root.call).map { |d| File.join(snap_root.call, d) }
                 .find { |d| JSON.parse(File.read(File.join(d, "envelope.json")))
                                 .dig("origin", "kind") == "MCP_TEXT" }
    env = JSON.parse(File.read(File.join(env_dir, "envelope.json")))
    C.check("共用 capture source：envelope 記下 MCP provenance（不是檔名）",
            env["origin"].slice("kind", "executor_ref", "capture_surface").inspect,
            env.dig("origin", "kind") == "MCP_TEXT" &&
            env.dig("origin", "executor_ref") == "Claude Code" &&
            env.dig("origin", "capture_surface") == OMOS::Runtime::SURFACES[:mcp])
    C.check("共用 capture source：capture_surface 不再寫死成 LOCAL_CLI_IMPORT",
            File.read(File.join(OMOS::Contract::ARTIFACT_ROOT,
                                "lib/omos/evidence_snapshot.rb"))
                .include?('"capture_surface" => "LOCAL_CLI_IMPORT"').to_s,
            !File.read(File.join(OMOS::Contract::ARTIFACT_ROOT,
                                 "lib/omos/evidence_snapshot.rb"))
                 .include?('"capture_surface" => "LOCAL_CLI_IMPORT"'))

    # provenance 缺漏一律拒絕（B 線不得用空值湊過去）
    %w[executor_ref executor_session_ref].each do |field|
      bad_prov = { "executor_ref" => "Claude Code",
                   "executor_session_ref" => "s-cap" }.reject { |k, _| k == field }
      code = begin
        OMOS::CaptureSource::Build.from_text("x", profile: "PLAIN_TEXT_V1",
                                             provenance: bad_prov)
        "沒擋"
      rescue OMOS::EvidenceSnapshot::Rejected => e
        e.code
      end
      C.check("共用 capture source：provenance 缺 #{field} 即拒絕", code,
              code == "INBOX_CAPTURE_PROVENANCE_INCOMPLETE")
    end
    bad_profile = begin
      OMOS::CaptureSource::Build.from_text("x", profile: "HTML_V1",
                                           provenance: { "executor_ref" => "a",
                                                         "executor_session_ref" => "b" })
      "沒擋"
    rescue OMOS::EvidenceSnapshot::Rejected => e
      e.code
    end
    C.check("共用 capture source：未支援的 profile 即拒絕（不猜）", bad_profile,
            bad_profile == "INBOX_UNSUPPORTED_FORMAT")

    # 同為 MCP_TEXT：**同 profile 才 replay，不同 profile 要衝突**。
    # review P1：原本只比種類，於是第二次明確指定的 profile 被靜默忽略。
    rep_text = "# 同一段文字\n\n用來驗 replay。\n"
    mk_text = lambda do |profile|
      OMOS::CaptureSource::Build.from_text(
        rep_text, profile: profile,
        provenance: { "executor_ref" => "Claude Code", "executor_session_ref" => "s-rep" }
      )
    end
    first_md = OMOS::Inbox.import_source(
      cap_rt, cap_store, mk_text.call("MARKDOWN_TEXT_V1"), memory_kind: "DECISION",
      owner_ref: F::EMP, tenant_id: F::TENANT,
      surface: OMOS::Runtime::SURFACES[:mcp], binding: mcp_binding
    )
    same_profile = OMOS::Inbox.import_source(
      cap_rt, cap_store, mk_text.call("MARKDOWN_TEXT_V1"), memory_kind: "DECISION",
      owner_ref: F::EMP, tenant_id: F::TENANT,
      surface: OMOS::Runtime::SURFACES[:mcp], binding: mcp_binding
    )
    C.check("MCP_TEXT 同 profile 重放是採用既有快照（對照組）",
            "first=#{first_md[:candidate_id].to_s[-6..]} again=#{same_profile[:candidate_id].to_s[-6..]}",
            first_md[:candidate_id] == same_profile[:candidate_id])
    diff_profile = begin
      OMOS::Inbox.import_source(
        cap_rt, cap_store, mk_text.call("PLAIN_TEXT_V1"), memory_kind: "DECISION",
        owner_ref: F::EMP, tenant_id: F::TENANT,
        surface: OMOS::Runtime::SURFACES[:mcp], binding: mcp_binding
      )
      "沒擋"
    rescue OMOS::EvidenceSnapshot::Rejected => e
      e.code
    end
    C.check("MCP_TEXT 同內容不同 profile 必須衝突（不得靜默沿用第一次的 profile）",
            diff_profile, diff_profile == "INBOX_EVIDENCE_SOURCE_CONFLICT")

    # 跨種類同內容要衝突：不得靜默混用來源識別
    same_text = File.read(note)
    cross = begin
      OMOS::Inbox.import_source(
        cap_rt, cap_store,
        OMOS::CaptureSource::Build.from_text(
          same_text, profile: "MARKDOWN_TEXT_V1",
          provenance: { "executor_ref" => "Claude Code", "executor_session_ref" => "s-x" }
        ),
        memory_kind: "DECISION", owner_ref: F::EMP, tenant_id: F::TENANT,
        surface: OMOS::Runtime::SURFACES[:mcp], binding: mcp_binding
      )
      "沒擋"
    rescue OMOS::EvidenceSnapshot::Rejected => e
      e.code
    end
    C.check("共用 capture source：相同內容跨來源種類要報衝突（不靜默混用）",
            cross, cross == "INBOX_EVIDENCE_SOURCE_CONFLICT")
  end

  # --- 關帳在場確認（卡 C1～C7）------------------------------------------
  #
  # **定位**：讓關帳無法靜默完成。**不**宣稱不可偽造——`localizedReason`
  # 是呼叫端給的（研究包 §3），所以呼叫端能顯示合理理由而做別的事。
  # 證據欄位是 `user_presence_at`，不是 informed_consent。
  # **直接竄改 Store 不在宣稱範圍**（Owner 明訂）。
  Dir.mktmpdir("omos-3a-presence") do |pdir|
    p_store = File.join(pdir, "p.db")
    p_rt = OMOS::Runtime.open(p_store)
    # 合法的 closeout payload。必填欄位來自
    # `WeeklyCloseoutHistory::REQUIRED_FIELDS`——不自己列，避免與契約脫節。
    closeout = {
      "review_period_id" => "urn:omos:personal-memory:review-period:2026-W40",
      "scheduled_review_period_start" => "2026-09-28",
      "scheduled_anchor_at" => "2026-10-04T12:00:00Z",
      "actual_closeout_at" => "2026-10-04T12:30:00Z",
      "attempt_kind" => "SCHEDULED",
      "final_status" => "NO_PROMOTION",
      "catch_up_deadline_passed" => false,
      "selected_item_refs" => [],
      "item_dispositions" => {},
      # L4 之後對答內容是寫入 closeout 的必要條件。這一組驗的是在場確認，
      # 所以帶一份完整的（`selected_item_refs` 是空的，`decided_by` 也空）。
      "interview" => { "questions" => ["這週有什麼要記的？"], "answers" => ["沒有"],
                       "decided_by" => {} }
    }

    # 測試用的 double。**注入在測試原始碼裡看得見**（C6 另有斷言確認產品碼
    # 不注入）。conformance 下真的 Presence 會直接 raise，所以忘了注入
    # 不會變成「安靜地跳過 gate」，而是當場失敗。
    confirmed = Class.new do
      attr_reader :calls, :reasons
      def enabled?(*) = true
      def initialize = (@calls = 0; @reasons = [])
      def confirm!(reason:, now: Time.now.utc)
        @calls += 1
        @reasons << reason
        now.utc.iso8601
      end
    end.new
    refused = Class.new do
      def enabled?(*) = true
      def confirm!(reason:, now: Time.now.utc)
        raise OMOS::Runtime::Rejected.new("PMR_PRESENCE_NOT_CONFIRMED", "使用者取消")
      end
    end.new

    # C1 確認成功 → 關帳完成，證據含 user_presence_at
    p_rt.presence = confirmed
    c1 = p_rt.commit_closeout(closeout: closeout, surface: CLI)
    C.check("C1 在場確認成功後關帳完成，且回傳 user_presence_at",
            "presence_calls=#{confirmed.calls} keys=#{c1.keys.sort.inspect}",
            confirmed.calls == 1 && c1[:user_presence_at].to_s.match?(/\A\d{4}-\d{2}-\d{2}T/))
    C.check("C1 提示理由帶得出期別（幫使用者發現異常；明寫不構成防護）",
            confirmed.reasons.first.to_s,
            confirmed.reasons.first.to_s.include?("2026-W40"))

    # C2 確認失敗 → 拒絕且不落地
    p_rt2 = OMOS::Runtime.open(File.join(pdir, "p2.db"))
    p_rt2.presence = refused
    rows_before = p_rt2.store.db.get_first_value("SELECT COUNT(*) FROM memory_rows")
    c2 = begin
      p_rt2.commit_closeout(closeout: closeout, surface: CLI)
      "沒擋"
    rescue OMOS::Runtime::Rejected => e
      e.code
    end
    rows_after = p_rt2.store.db.get_first_value("SELECT COUNT(*) FROM memory_rows")
    C.check("C2 在場確認失敗即拒絕", c2, c2 == "PMR_PRESENCE_NOT_CONFIRMED")
    C.check("C2 被拒時關帳完全沒有落地", "#{rows_before} → #{rows_after}",
            rows_before == rows_after)

    # C3 helper 缺失／損壞／不可執行一律拒絕（fail closed，無降級繞過）
    real_helper = OMOS::Presence.helper_path
    real_sum = OMOS::Presence.checksum_path
    C.check("C3 交付的 helper 本身通過完整性檢查（對照組）",
            OMOS::Presence.helper_problem.inspect, OMOS::Presence.helper_problem.nil?)
    fake_helper = File.join(pdir, "helper")
    fake_sum = File.join(pdir, "helper.sha256")
    C.check("C3 helper 不存在即拒絕",
            OMOS::Presence.problem_for(helper: fake_helper, checksum: fake_sum).to_s[0, 20],
            OMOS::Presence.problem_for(helper: fake_helper,
                                       checksum: fake_sum).to_s.include?("不存在"))
    FileUtils.cp(real_helper, fake_helper)
    File.chmod(0o644, fake_helper)
    C.check("C3 helper 不可執行即拒絕",
            OMOS::Presence.problem_for(helper: fake_helper, checksum: real_sum).to_s[0, 24],
            OMOS::Presence.problem_for(helper: fake_helper,
                                       checksum: real_sum).to_s.include?("不可執行"))
    File.chmod(0o755, fake_helper)
    File.open(fake_helper, "ab") { |f| f.write("tamper") }
    C.check("C3 helper 被竄改（checksum 不符）即拒絕",
            OMOS::Presence.problem_for(helper: fake_helper, checksum: real_sum).to_s[0, 26],
            OMOS::Presence.problem_for(helper: fake_helper,
                                       checksum: real_sum).to_s.include?("checksum 不符"))
    C.check("C3 checksum 檔不存在即拒絕",
            OMOS::Presence.problem_for(helper: real_helper, checksum: fake_sum).to_s[0, 24],
            OMOS::Presence.problem_for(helper: real_helper,
                                       checksum: fake_sum).to_s.include?("checksum 檔不存在"))

    # conformance 下真的 Presence 一律 raise（機器強制，不靠人遵守）
    C.check("conformance 下真的 Presence 不得呼叫生物辨識（機器強制）",
            (begin
               OMOS::Presence.confirm!(reason: "x")
               "沒擋"
             rescue OMOS::Runtime::Rejected => e
               e.code
             end),
            (begin
               OMOS::Presence.confirm!(reason: "x")
               false
             rescue OMOS::Runtime::Rejected => e
               e.code == "PMR_PRESENCE_HELPER_UNAVAILABLE"
             end))

    # fail-closed 判定本身要可觀測。
    # 這兩組原本走不到——`confirm!` 在 conformance 下第一行就 raise，
    # 所以「helper 缺失放行」與「未知退出碼當成功」是假綠（變異 R4／R5）。
    C.expect_rejected("C3 helper 有問題時 guard 一律 raise（不得放行）",
                      "PMR_PRESENCE_HELPER_UNAVAILABLE", p_rt.store) do
      OMOS::Presence.guard_helper!("helper 不存在：假的")
    end
    C.check("C3 helper 沒問題時 guard 不 raise（對照組）",
            OMOS::Presence.guard_helper!(nil).inspect,
            OMOS::Presence.guard_helper!(nil).nil?)
    C.check("C1 退出碼 0 回確認時間",
            OMOS::Presence.outcome!(0, "").to_s[0, 10],
            OMOS::Presence.outcome!(0, "").match?(/\A\d{4}-\d{2}-\d{2}T/))
    { 10 => "PMR_PRESENCE_NOT_CONFIRMED",
      11 => "PMR_PRESENCE_CAPABILITY_UNAVAILABLE",
      12 => "PMR_PRESENCE_HELPER_UNAVAILABLE",
      139 => "PMR_PRESENCE_HELPER_UNAVAILABLE",
      nil => "PMR_PRESENCE_HELPER_UNAVAILABLE" }.each do |status, code|
      got = begin
        OMOS::Presence.outcome!(status, "e")
        "沒擋"
      rescue OMOS::Runtime::Rejected => e
        e.code
      end
      C.check("C3 退出碼 #{status.inspect} → #{code}（未知碼不得當成成功）", got,
              got == code)
    end

    # `confirm!` 的**接線**只能用原始碼層斷言，不是執行驗證。
    #
    # 誠實說明：conformance 下 `confirm!` 第一行就 raise（不得呼叫真的生物
    # 辨識），所以「它有沒有真的呼叫 guard_helper! 與 outcome!」**執行不到**。
    # 上面那幾條驗的是兩支純判定本身；這一條只保證接線沒被拆掉。
    # 真的端到端要一次實體碰觸，屬 Owner 手動驗收（卡 §4 C5）。
    confirm_body = begin
      src = File.read(File.join(OMOS::Contract::ARTIFACT_ROOT, "lib/omos/presence.rb"))
      src[/def confirm!.*?\n    end/m].to_s
    end
    wired = %w[guard_helper! outcome! helper_path].select { |m| confirm_body.include?(m) }
    C.check("【原始碼層，非執行】confirm! 必須接上 guard_helper!／outcome!／helper_path",
            wired.inspect, wired.size == 3)
    C.check("【原始碼層，非執行】confirm! 不得自己回時間（繞過 outcome!）",
            confirm_body.scan(/now\.utc\.iso8601/).size.to_s,
            !confirm_body.match?(/now\.utc\.iso8601/))

    # 在場確認的開關要讀**被告知的那份 receipt**，不是 process HOME。
    #
    # review P1：`Presence.enabled?` 原本只讀 process `HOME`，於是
    # `doctor --home X` 與 `cli --home X` 都忽略 X 裡的設定——使用者在目標
    # home 明確開啟也不生效。這與 `Doctor` 原本忽略自己 `product_root` 是
    # 同一類錯誤：**用了全域路徑，而不是被告知的那個。**
    Dir.mktmpdir("omos-3a-flag") do |fdir|
      on = File.join(fdir, "on.json")
      off = File.join(fdir, "off.json")
      File.write(on, JSON.generate({ OMOS::Presence::RECEIPT_FLAG => true }))
      File.write(off, JSON.generate({}))
      C.check("在場確認開關：明確 true 的 receipt → 啟用",
              OMOS::Presence.enabled?(on).to_s, OMOS::Presence.enabled?(on))
      C.check("在場確認開關：沒有該鍵 → 關閉（預設）",
              OMOS::Presence.enabled?(off).to_s, !OMOS::Presence.enabled?(off))
      C.check("在場確認開關：receipt 不存在 → 關閉",
              OMOS::Presence.enabled?(File.join(fdir, "nope.json")).to_s,
              !OMOS::Presence.enabled?(File.join(fdir, "nope.json")))
      File.write(File.join(fdir, "bad.json"), "不是 JSON")
      C.check("在場確認開關：receipt 壞掉 → 關閉（不炸、不猜）",
              OMOS::Presence.enabled?(File.join(fdir, "bad.json")).to_s,
              !OMOS::Presence.enabled?(File.join(fdir, "bad.json")))

      # Runtime 要用被告知的那份，不是 process HOME
      flag_store = File.join(fdir, "flag.db")
      rt_on = OMOS::Runtime.open(flag_store, receipt_path: on)
      rt_off = OMOS::Runtime.open(flag_store, receipt_path: off)
      C.check("Runtime 讀被告知的 receipt（on → gate 啟用）",
              rt_on.presence_receipt_path == on ? "on" : rt_on.presence_receipt_path.to_s,
              rt_on.presence_receipt_path == on)
      C.check("Runtime 讀被告知的 receipt（off → gate 關閉）",
              rt_off.presence_receipt_path == off ? "off" : rt_off.presence_receipt_path.to_s,
              rt_off.presence_receipt_path == off)
      # 不給時才退回 process HOME——而且是明確退回，不是忽略參數
      C.check("Runtime 沒被告知時才退回 process HOME 的 receipt",
              OMOS::Runtime.open(flag_store).presence_receipt_path ==
                File.expand_path(OMOS::Installer::RECEIPT_PATH) ? "退回預設" : "錯",
              OMOS::Runtime.open(flag_store).presence_receipt_path ==
                File.expand_path(OMOS::Installer::RECEIPT_PATH))
      # 產品碼不得在 Presence.enabled? 不帶參數的情況下呼叫（＝讀全域）
      # **排除註解行**：runtime.rb 的註解本來就在解釋這個坑，比對原始字串會
      # 抓到自己的說明文字（C7 那條踩過同一個坑）。
      callers = Dir.glob(File.join(OMOS::Contract::ARTIFACT_ROOT, "lib/omos/**/*.rb"))
                   .select do |f|
                     File.readlines(f).reject { |l| l.strip.start_with?("#") }
                         .join.match?(/(?:Presence|presence)\.enabled\?(?!\()/)
                   end
                   .map { |f| f.sub("#{OMOS::Contract::ARTIFACT_ROOT}/", "") }
      C.check("產品碼不得呼叫無參數的 enabled?（那等於讀 process HOME）",
              callers.inspect, callers.empty?)
    end

    # identity guard **兩個方向都要擋**。
    #
    # 第一版只在 OMOS_CONFORMANCE 存在時驗，於是只證明了一半：
    # conformance 不會誤用正式 helper（成立），但 **production 不會誤用測試
    # stub（不成立）** ——review 當場重現 unset OMOS_CONFORMANCE ＋ 自稱
    # TEST_STUB ＋ checksum 合法時，confirm! 直接回時間 exit 0。
    { ["PRODUCTION", false] => :ok, ["TEST_STUB", true] => :ok,
      ["TEST_STUB", false] => :reject, ["PRODUCTION", true] => :reject,
      ["BOGUS", false] => :reject, ["BOGUS", true] => :reject,
      [nil, false] => :reject, [nil, true] => :reject }.each do |(identity, conf), want|
      got = begin
        OMOS::Presence.guard_identity!(identity, conformance: conf)
        :ok
      rescue OMOS::Runtime::Rejected
        :reject
      end
      label = conf ? "conformance" : "production"
      C.check("identity guard：#{label} ＋ 自稱 #{identity.inspect} → #{want}",
              got.to_s, got == want)
    end

    # reviewer 指定的端到端反證：**拿測試 artifact、移除 OMOS_CONFORMANCE**。
    # 用 subprocess 做，因為本行程的 OMOS_CONFORMANCE 不能動
    # （support.rb 在最上面就設了，而它是其他 guard 的依據）。
    stub_artifact = File.join(pdir, "stub-artifact")
    FileUtils.mkdir_p(File.join(stub_artifact, "lib"))
    FileUtils.cp_r(File.join(OMOS::Contract::ARTIFACT_ROOT, "lib/omos"),
                   File.join(stub_artifact, "lib"))
    # `governance/` 一定要一起複製：`Contract` 沒有本地 governance 時會往
    # repo 根找，而複製出來的 artifact 位置不同，會 LoadError。
    FileUtils.cp_r(File.join(OMOS::Contract::ARTIFACT_ROOT, "governance"), stub_artifact)
    Support::PresenceStub.install!(stub_artifact)
    probe = File.join(pdir, "probe.rb")
    File.write(probe, <<~RUBY)
      require "bundler/setup"
      require "omos/runtime"
      require "omos/presence"
      begin
        OMOS::Presence.confirm!(reason: "x")
        puts "ACCEPTED"
      rescue OMOS::Runtime::Rejected => e
        puts e.code
      end
    RUBY
    probe_run = lambda do |env_extra|
      # 清掉 bundler 在本行程設的 RUBYOPT／RUBYLIB——繼承過去會讓子行程把
      # probe 的路徑當成 `-r` 的參數。probe 自己 require bundler/setup。
      env = ENV.to_h.merge("BUNDLE_GEMFILE" =>
                             File.join(OMOS::Contract::ARTIFACT_ROOT, "Gemfile"))
      env["RUBYOPT"] = nil
      env["RUBYLIB"] = nil
      # **要 unset 的 key 必須留在 hash 裡並設成 nil。** 從 hash 刪掉只會讓
      # 子行程繼承父行程的值（Open3 預設是合併，不是取代）——第一版就是
      # 這樣寫，導致 production 探針其實帶著 OMOS_CONFORMANCE 跑。
      env_extra.each { |k, v| env[k] = v }
      out, = Open3.capture2(env, RbConfig.ruby,
                            "-I#{File.join(stub_artifact, "lib")}", probe)
      out.strip
    end
    prod_probe = probe_run.call("OMOS_CONFORMANCE" => nil)
    C.check("端到端：production（無 OMOS_CONFORMANCE）拿測試 stub 必須被拒",
            prod_probe, prod_probe == "PMR_PRESENCE_HELPER_UNAVAILABLE")
    conf_probe = probe_run.call("OMOS_CONFORMANCE" => "1")
    C.check("端到端：conformance 拿測試 stub 可以通過（對照組）",
            conf_probe, conf_probe == "ACCEPTED")

    # C4 三個受支援入口都匯入 Runtime#commit_closeout（Ripper 枚舉）
    callers = []
    %w[cli.rb mcp_server.rb].each do |f|
      src = File.read(File.join(OMOS::Contract::ARTIFACT_ROOT, "lib/omos", f))
      walk = lambda do |node, current|
        return unless node.is_a?(Array)

        here = current
        if %i[def defs].include?(node[0])
          name = node[0] == :def ? node[1] : node[3]
          here = name[1] if name.is_a?(Array)
        end
        # `define_singleton_method(:call) do … end` 不是 def，Ripper 看到的是
        # method_add_block。MCP 的 tool 就是這樣定義的，不處理會變成無名。
        if node[0] == :method_add_block
          callish = node[1].to_s
          if callish.include?("define_singleton_method") || callish.include?("define_method")
            m = node[1].flatten.each_cons(2).find { |a, b| a == :@label || (a == :symbol) }
            sym = node[1].flatten.select { |x| x.is_a?(String) }
            here = sym.last if sym.any?
          end
        end
        callers << [f, here] if node[0] == :@ident && node[1] == "commit_closeout"
        node.each { |c| walk.call(c, here) }
      end
      walk.call(Ripper.sexp(src), nil)
    end
    entries = callers.map { |f, m| "#{f}##{m}" }.uniq.sort
    C.check("C4 commit_closeout 的呼叫點正是三個受支援入口（Ripper 枚舉）",
            entries.inspect,
            entries == ["cli.rb#cmd_closeout", "cli.rb#cmd_review_closeout",
                        "mcp_server.rb#call"].sort)

    # C6 產品碼不得注入 presence double
    # `**/*.rb` 遞迴：原本只掃 `lib/omos/*.rb`，runtime/ 底下的切片不在內
    # （review 2026-10-08：在 acceptance_slice 加 `self.presence = double`，166/166 照樣 PASS）。
    # 保留相對路徑，失敗訊息才分得出是哪個檔。
    omos_root = File.join(OMOS::Contract::ARTIFACT_ROOT, "lib/omos")
    product_src = Dir.glob(File.join(omos_root, "**/*.rb"))
                     .map { |f| [f.sub("#{omos_root}/", ""), File.read(f)] }
    injectors = product_src.select { |_, src| src.include?(".presence =") }.map(&:first)
    C.check("C6 產品碼不得注入 presence double（只有測試能注入）",
            injectors.inspect, injectors.empty?)
    C.check("C6 掃描涵蓋 runtime/ 底下的切片（防只掃 lib/omos/*.rb 而變盲）",
            product_src.map(&:first).grep(%r{\Aruntime/}).inspect,
            product_src.map(&:first).grep(%r{\Aruntime/}).size >= 2)

    # C7 證據欄位名鎖定，且不得碰 personal_acceptance_ref
    C.check("C7 證據欄位名鎖定 user_presence_at",
            c1.keys.sort.inspect, c1.key?(:user_presence_at))
    # **排除註解行**：presence.rb 的註解本來就寫著「不得寫進
    # personal_acceptance_ref」，比對原始字串會抓到自己的說明文字。
    code_only = lambda do |file|
      File.readlines(File.join(OMOS::Contract::ARTIFACT_ROOT, file))
          .reject { |l| l.strip.start_with?("#") }.join
    end
    presence_code = code_only.call("lib/omos/presence.rb")
    runtime_code = RUNTIME_FILES.map { |f| code_only.call(f) }.join
    C.check("C7 presence 不得寫入 personal_acceptance_ref（Owner 明訂）",
            [presence_code, runtime_code].join.scan(/personal_acceptance_ref/).uniq.inspect,
            !presence_code.include?("personal_acceptance_ref") &&
            !runtime_code.match?(/presence_at.*personal_acceptance|personal_acceptance.*presence_at/))
    C.check("C7 不得出現 informed_consent／accepted_by_human 這類過強措辭",
            [presence_code, runtime_code].join.scan(/informed_consent|accepted_by_human/)
                                          .uniq.inspect,
            ![presence_code, runtime_code].join.match?(/informed_consent|accepted_by_human/))

    # helper 的預編譯產物必須同時支援兩種 CPU（Owner：啟用前驗證相容性）
    archs = `lipo -archs #{OMOS::Presence.helper_path.shellescape} 2>/dev/null`.split
    C.check("預編譯 helper 同時支援 arm64 與 x86_64（不得只出一種）",
            archs.inspect, (%w[arm64 x86_64] - archs).empty?)
    C.check("helper 原始碼一同納入交付（Owner 明訂）",
            File.file?(File.join(OMOS::Contract::ARTIFACT_ROOT,
                                 "helper/presence/presence_confirm.swift")).to_s,
            File.file?(File.join(OMOS::Contract::ARTIFACT_ROOT,
                                 "helper/presence/presence_confirm.swift")))
  end
  # --- G1 關帳要帶對答內容（Owner 裁決 2026-10-02，L4）--------------------
  #
  # **定位**：不是防護，是**可稽核**。AI 可以編一段假的對答填進來——
  # 軟體層做不到不可偽造。做到的是：偷關帳不可能靜默（會被拒且留痕），
  # 而使用者是唯一看得出「那不是我說的」的人。
  #
  # **L4 撤銷了先前 J1 的「存一筆未確認的 closeout」解讀**：契約的
  # `WRC_CLOSEOUT_AFTER_TERMINAL` 規定 terminal 之後不得再追加，所以那樣會
  # 永久堵住使用者之後的正確關帳。改成拒絕 ＋ 寫 operation journal。
  #
  # **驗收全部走真正的 CLI 出口**——上一版直接組 payload 呼叫 Runtime，
  # 所以 builder／receipt／skip／CLI 輸出的缺陷一個都沒抓到。
  Dir.mktmpdir("omos-3a-g1") do |gdir|
    ghome = File.join(gdir, "home")
    FileUtils.mkdir_p(ghome)
    gexe = File.join(OMOS::Contract::ARTIFACT_ROOT, "exe/omos-personal-memory")
    gstore = File.join(ghome, ".omos/personal-memory/personal.db")
    genv = { "HOME" => ghome }
    grun = lambda do |*args|
      o, e, st = Open3.capture3(genv, gexe, *args, "--home", ghome)
      [o + e, st.exitstatus]
    end
    grun.call("install", "--owner", F::EMP, "--tenant", F::TENANT)
    greceipt = File.join(ghome, ".omos/personal-memory/install-receipt.json")
    gr = JSON.parse(File.read(greceipt))
    gr["weekly_review_origin_at"] = "2026-09-01T00:00:00Z"
    File.write(greceipt, JSON.pretty_generate(gr))

    # **單一連線**：Store 的連線是共用的，反覆 open/close 會讓後續查詢撞到
    # 「prepare called on a closed database」。
    probe_rt = OMOS::Runtime.open(gstore)
    gdb = ->(sql, *bind) { probe_rt.store.db.get_first_value(sql, bind) }
    counts = lambda do
      [gdb.call("SELECT COUNT(*) FROM closeouts"),
       gdb.call("SELECT COUNT(*) FROM closeouts WHERE is_terminal = 1"),
       gdb.call("SELECT COUNT(*) FROM operation_journal WHERE kind = ?",
                OMOS::Runtime::CLOSEOUT_REJECTED)]
    end

    full = File.join(gdir, "full.json")
    File.write(full, JSON.generate({ "questions" => ["這週真的決定了什麼？"],
                                     "answers" => ["WAL 週三定了"],
                                     "decided_by" => {} }))
    partial = File.join(gdir, "partial.json")
    File.write(partial, JSON.generate({ "questions" => ["a"], "answers" => [""],
                                        "decided_by" => {} }))

    # 驗收 1：三個正式入口，缺／壞 interview 都拒絕
    before = counts.call
    [[%w[review done --period 2026-W38], "review done 缺 interview"],
     [["review", "done", "--period", "2026-W37", "--interview", partial],
      "review done interview 不完整"],
     [%w[review skip --period 2026-W36], "review skip 缺 interview"]].each do |args, label|
      o, = grun.call(*args)
      C.check("驗收1 #{label} → PMR_CLOSEOUT_INTERVIEW_REQUIRED",
              o[/PMR_CLOSEOUT_INTERVIEW_REQUIRED/].to_s,
              o.include?("PMR_CLOSEOUT_INTERVIEW_REQUIRED"))
    end
    # 第三個入口：MCP CloseoutTool（走 Runtime，與 CLI 同一個最深入口）
    mcp_rt = probe_rt
    mcp_refused = begin
      mcp_rt.commit_closeout(
        closeout: F.closeout("urn:omos:personal-memory:review-period:2026-W35",
                             "urn:omos:personal-memory:candidate:01900000-0000-7000-8000-0000000000c9",
                             "NO_PROMOTION", "SCHEDULED").tap { |c| c.delete("interview") },
        surface: CLI
      )
      "沒擋"
    rescue OMOS::Runtime::Rejected => e
      e.code
    end
    C.check("驗收1 第三個入口（Runtime／MCP CloseoutTool）同樣拒絕",
            mcp_refused, mcp_refused == "PMR_CLOSEOUT_INTERVIEW_REQUIRED")

    after = counts.call
    # 驗收 2：每次拒絕恰好增加一筆 CLOSEOUT_REJECTED
    C.check("驗收2 每次拒絕恰好 +1 筆 CLOSEOUT_REJECTED（4 次拒絕）",
            "#{before[2]} → #{after[2]}", after[2] - before[2] == 4)
    # 驗收 3：closeouts 筆數與 terminal 狀態完全不變
    C.check("驗收3 closeouts 筆數不變", "#{before[0]} → #{after[0]}", before[0] == after[0])
    C.check("驗收3 terminal 數不變", "#{before[1]} → #{after[1]}", before[1] == after[1])
    # 驗收 4：outstanding 仍為 MISSING
    hist, = grun.call("review", "history")
    C.check("驗收4 被拒之後該週仍是 MISSING（提示不清）",
            hist[/x 2026-W38[^\n]*/].to_s[0, 40], hist.match?(/x 2026-W38\s+MISSING/))
    C.check("驗收4 history 顯示被拒次數（使用者看得見）",
            hist[/⚠[^\n]*/].to_s[0, 44], hist.include?("次關帳嘗試因為沒有附對答內容被拒"))

    # 驗收 5：隨後帶完整 interview 可正常 terminal closeout
    done, dst = grun.call("review", "done", "--period", "2026-W38", "--interview", full)
    C.check("驗收5 隨後帶完整 interview 可正常 terminal closeout",
            "exit=#{dst} #{done[/terminal:\s*\S+/]}",
            dst.zero? && done.match?(/terminal:\s*true/))
    skipped, sst = grun.call("review", "skip", "--period", "2026-W36", "--interview", full)
    C.check("驗收5 review skip 帶完整 interview 也關得掉（SKIPPED terminal 保住）",
            "exit=#{sst} #{skipped[/terminal:\s*\S+/]}",
            sst.zero? && skipped.match?(/terminal:\s*true/))

    hist2, = grun.call("review", "history")
    C.check("驗收5 關帳後 history 印出問與答",
            hist2.scan(/^\s+[問答] .*/).first(2).inspect[0, 56],
            hist2.include?("問 這週真的決定了什麼？") && hist2.include?("答 WAL 週三定了"))
    C.check("驗收5 關帳後被拒的紀錄仍然看得見（可稽核）",
            hist2[/⚠[^\n]*/].to_s[0, 40], hist2.include?("⚠"))
    rec, = grun.call("review", "receipt", "--period", "2026-W38")
    C.check("驗收5 receipt 帶出被拒次數（不只在內部成立）",
            rec[/"rejected_attempts":[^\n]*/].to_s,
            rec.match?(/"rejected_attempts":\s*[1-9]/))

    # **順序**：interview 先驗，才做可選的 Touch ID。
    # 明知會拒絕還跳提示是在騷擾使用者（Owner 明訂）。
    order_rt = OMOS::Runtime.open(gstore)
    counting = Support::PresenceDouble.new
    order_rt.presence = counting
    order_code = begin
      order_rt.commit_closeout(
        closeout: { "review_period_id" => "urn:omos:personal-memory:review-period:2026-W33" },
        surface: CLI
      )
      "沒擋"
    rescue OMOS::Runtime::Rejected => e
      e.code
    end
    C.check("interview 先於 presence：缺對答時不得跳出任何確認提示",
            "code=#{order_code} presence_calls=#{counting.calls}",
            order_code == "PMR_CLOSEOUT_INTERVIEW_REQUIRED" && counting.calls.zero?)

    # 驗收 6：journal oracle 接受新事件，且不得用既有 kind 偽裝
    orc_rt = probe_rt
    log = orc_rt.operation_log
    rej_ops = log["operations"].select { |o| o["kind"] == OMOS::Runtime::CLOSEOUT_REJECTED }
    C.check("驗收6 journal oracle 接受 CLOSEOUT_REJECTED",
            OMOS::Contract.runtime_log_problem(log).inspect,
            OMOS::Contract.runtime_log_problem(log).nil?)
    C.check("驗收6 CLOSEOUT_REJECTED 不得宣稱 committed transaction（沒有東西落地）",
            rej_ops.map { |o| o["transaction"] }.uniq.inspect,
            !rej_ops.empty? && rej_ops.all? { |o| o["transaction"].nil? })
    # 不寫死次數（前面每加一條拒絕的檢查就會變）——驗的是「有自己的 kind
    # 而且不是 CLOSEOUT_COMMIT」。
    C.check("驗收6 拒絕事件有自己的 kind，不是 CLOSEOUT_COMMIT",
            log["operations"].map { |o| o["kind"] }.tally.inspect[0, 70],
            rej_ops.size.positive? &&
            rej_ops.none? { |o| o["kind"] == "CLOSEOUT_COMMIT" })
    # **最小 envelope**（review P1）：只有週期與原因，不得帶整份未驗證的
    # closeout——那會把任意欄位含敏感內容永久落地。
    C.check("驗收6 拒絕事件只帶週期與原因（最小 envelope）",
            rej_ops.map { |o| o["rejection"]&.keys&.sort }.uniq.inspect,
            rej_ops.all? { |o| o["rejection"].is_a?(Hash) &&
                               o["rejection"].keys.sort == %w[reason_code review_period_id] })
    C.check("驗收6 拒絕事件不得帶 closeout payload（未驗證的 request 不落地）",
            rej_ops.map { |o| o["closeout"] }.uniq.inspect,
            rej_ops.all? { |o| o["closeout"].nil? })
    C.check("驗收6 拒絕事件看得出想關哪一週",
            rej_ops.map { |o| o.dig("rejection", "review_period_id").to_s[-8..] }.uniq.sort.inspect,
            rej_ops.all? { |o| o.dig("rejection", "review_period_id").to_s.start_with?("urn:omos:") })
    C.check("驗收6 拒絕事件走 rejected_path（不宣稱走過 transaction／store write）",
            rej_ops.map { |o| o["path"] }.uniq.inspect,
            rej_ops.all? { |o| o["path"] == OMOS::Contract.rejected_path })

    # **偽造一份壞 log，斷言 oracle 會拒絕。**
    #
    # review P1：只驗「產品不產生 transaction」是不夠的——那只證明投影乾淨，
    # 沒有證明 oracle 擋得住偽裝。拿掉 oracle 的反向 guard 時，產品仍然正確，
    # 所以沒有任何檢查轉紅（本輪變異 Y2／Y4 當場證實是假綠）。
    forge = lambda do |&edit|
      copy = Marshal.load(Marshal.dump(log))
      op = copy["operations"].find { |o| o["kind"] == OMOS::Runtime::CLOSEOUT_REJECTED }
      edit.call(op)
      OMOS::Contract.runtime_log_problem(copy)
    end
    C.check("oracle 擋下：拒絕事件宣稱 committed transaction",
            forge.call { |o| o["transaction"] = { "committed" => true } }.to_s,
            forge.call { |o| o["transaction"] = { "committed" => true } } ==
              "PMR_REJECTED_CLAIMS_TRANSACTION")
    C.check("oracle 擋下：拒絕事件沿用 write_path",
            forge.call { |o| o["path"] = OMOS::Contract.write_path }.to_s,
            forge.call { |o| o["path"] = OMOS::Contract.write_path } ==
              "PMR_PATH_NOT_DECLARED_PATH")
    C.check("oracle 擋下：envelope 夾帶額外欄位（未驗證的 request 不得落地）",
            forge.call { |o| o["rejection"]["secret"] = "x" }.to_s,
            forge.call { |o| o["rejection"]["secret"] = "x" } ==
              "PMR_REJECTION_ENVELOPE_INVALID")
    C.check("oracle 擋下：envelope 缺 reason_code",
            forge.call { |o| o["rejection"].delete("reason_code") }.to_s,
            forge.call { |o| o["rejection"].delete("reason_code") } ==
              "PMR_REJECTION_ENVELOPE_INVALID")
    C.check("oracle 擋下：envelope 的 review_period_id 是空的",
            forge.call { |o| o["rejection"]["review_period_id"] = "  " }.to_s,
            forge.call { |o| o["rejection"]["review_period_id"] = "  " } ==
              "PMR_REJECTION_ENVELOPE_INVALID")
    C.check("oracle 擋下：拒絕事件改記成 CLOSEOUT_COMMIT（偽裝成一次成功關帳）",
            forge.call { |o| o["kind"] = "CLOSEOUT_COMMIT" }.to_s,
            !forge.call { |o| o["kind"] = "CLOSEOUT_COMMIT" }.nil?)
    C.check("oracle 擋下：reason_code 被改成別的值（拒絕原因不得亂寫）",
            forge.call { |o| o["rejection"]["reason_code"] = "NOT_AN_INTERVIEW_ERROR" }.to_s,
            forge.call { |o| o["rejection"]["reason_code"] = "NOT_AN_INTERVIEW_ERROR" } ==
              "PMR_REJECTION_ENVELOPE_INVALID")
    C.check("oracle 對未動過的真實 log 回 nil（對照組）",
            OMOS::Contract.runtime_log_problem(log).inspect,
            OMOS::Contract.runtime_log_problem(log).nil?)

    # 驗收 7：垃圾請求不得被記成「某週的 interview 拒絕」
    g7 = probe_rt
    before7 = gdb.call("SELECT COUNT(*) FROM operation_journal WHERE kind = ?",
                       OMOS::Runtime::CLOSEOUT_REJECTED)
    [[-> { g7.commit_closeout(closeout: "不是 Hash", surface: CLI) }, "closeout 不是 Hash"],
     [-> { g7.commit_closeout(closeout: {}, surface: CLI) }, "連 period 都沒有"],
     [-> { g7.commit_closeout(closeout: { "review_period_id" => "  " }, surface: CLI) },
      "period 是空白"],
     [-> { g7.commit_closeout(closeout: { "review_period_id" => "x" }, surface: "HTTP_TUNNEL") },
      "未授權的 surface"]].each do |fn, label|
      code = begin
        fn.call
        "沒擋"
      rescue OMOS::Runtime::Rejected => e
        e.code
      end
      C.check("驗收7 #{label} → 被拒，且**不是** INTERVIEW_REQUIRED", code,
              code != "PMR_CLOSEOUT_INTERVIEW_REQUIRED" && code != "沒擋")
    end
    after7 = gdb.call("SELECT COUNT(*) FROM operation_journal WHERE kind = ?",
                      OMOS::Runtime::CLOSEOUT_REJECTED)
    C.check("驗收7 垃圾請求不得增加 CLOSEOUT_REJECTED（不宣稱是某週的 interview 拒絕）",
            "#{before7} → #{after7}", before7 == after7)

    # 壞掉的 interview JSON 要明確報錯，不得當成「沒給」
    badf = File.join(gdir, "bad.json")
    File.write(badf, "不是 JSON")
    bo, bst = grun.call("review", "done", "--period", "2026-W34", "--interview", badf)
    C.check("壞掉的 interview JSON 明確報錯（不當成沒給）",
            "exit=#{bst} #{bo[/REVIEW_INTERVIEW_NOT_JSON/]}",
            !bst.zero? && bo.include?("REVIEW_INTERVIEW_NOT_JSON"))
  end

  # Interview.problem 的逐項規則
  sel = ["urn:omos:personal-memory:candidate:01900000-0000-7000-8000-0000000000d7"]
  [[{}, nil, "空 hash"],
   [{ "questions" => [""], "answers" => ["x"], "decided_by" => {} }, nil, "questions 空字串"],
   [{ "questions" => ["q"], "answers" => [nil], "decided_by" => {} }, nil, "answers nil"],
   [{ "questions" => ["q"], "answers" => ["   "], "decided_by" => {} }, nil, "answers 只有空白"],
   [{ "questions" => [123], "answers" => ["x"], "decided_by" => {} }, nil, "questions 非字串"],
   [{ "questions" => %w[a b], "answers" => ["x"], "decided_by" => {} }, nil, "數量不一致"],
   [{ "questions" => ["q"], "answers" => ["x"], "decided_by" => { "k" => "MAYBE" } }, nil,
    "decided_by 值不合法"],
   [{ "questions" => ["q"], "answers" => ["x"], "decided_by" => {} }, sel,
    "decided_by 缺了選到的項目"],
   [{ "questions" => ["q"], "answers" => ["x"], "decided_by" => { "其他" => "USER" } }, sel,
    "decided_by 有範圍外的項目"]
  ].each do |ivv, selected, label|
    C.check("interview #{label} → 不完整",
            OMOS::Interview.problem(ivv, selected).to_s[0, 30],
            !OMOS::Interview.problem(ivv, selected).nil?)
  end
  C.check("interview 完整且 decided_by 與 selected 對齊 → 完整（對照組）",
          OMOS::Interview.problem({ "questions" => ["q"], "answers" => ["x"],
                                    "decided_by" => { sel.first => "USER" } }, sel).inspect,
          OMOS::Interview.problem({ "questions" => ["q"], "answers" => ["x"],
                                    "decided_by" => { sel.first => "USER" } }, sel).nil?)

  # --- 治理：被拒絕的寫入不得落地（直接查資料表）---
  #
  # **載具換掉了。** 這幾條原本拿 `write_row_via` 寫 Record 當載具，
  # 但 Record 現在整個寫不進去（Owner 裁決：一律
  # PMR_RECORD_MATERIALIZATION_UNAVAILABLE），用它當載具只會測到那個閘門。
  #
  # 分成兩類處理：
  #   · 測 **evaluator 對 Record 本體的判斷** → 直接呼叫 Contract.resource_problem，
  #     不經過寫入路徑。A4 落地後這些規則才會再被寫入路徑用到，覆蓋不能先掉。
  #   · 測 **write 自己的守衛**（row id 模板、CLI 宣稱 binding、遠端 surface、
  #     idempotency、supersedes）→ 換用 MemorySupportLink，那些邏輯與 kind 無關。
  before = store.db.get_first_value("SELECT COUNT(*) FROM memory_rows")

  # evaluator 對 Record 本體的判斷（不經寫入路徑）
  no_link = F.record_body(R2, L2, verification_receipt: F::FORGED_VERIFICATION_RECEIPT,
                          acceptance_receipt: F::FORGED_ACCEPTANCE_RECEIPT)
                .merge("support_link_refs" => [])
  C.check("evaluator：無 support link 的 Record 本體不合契約",
          Contract_problem = OMOS::Contract.resource_problem("PersonalMemoryRecord", no_link,
                                                             store.rows).to_s[0, 50],
          !OMOS::Contract.resource_problem("PersonalMemoryRecord", no_link, store.rows).nil?)
  unverified = F.record_body(R2, L1, verification_receipt: F::FORGED_VERIFICATION_RECEIPT,
                             acceptance_receipt: F::FORGED_ACCEPTANCE_RECEIPT)
  unverified["governance"] = unverified["governance"].merge("verification_status" => "NOT_CHECKED")
  C.check("evaluator：未驗證的 Record 本體不合契約",
          OMOS::Contract.resource_problem("PersonalMemoryRecord", unverified,
                                          store.rows).to_s[0, 50],
          !OMOS::Contract.resource_problem("PersonalMemoryRecord", unverified, store.rows).nil?)

  # write 自己的守衛（載具＝MemorySupportLink）
  C.expect_rejected("非 UUIDv7 的 row id 被拒", "PMR_ROW_ID_NOT_MATCHING_ID_TEMPLATE", store) do
    bad = "urn:omos:personal-memory:support-link:01900000-0000-4000-8000-000000000009"
    rt.write_row(kind: "MemorySupportLink", resource: F.link_body(bad, R1),
                 idempotency_key: "k-bad3", surface: CLI)
  end
  C.expect_rejected("CLI 宣稱 host binding 被拒", "PMR_CLI_OPERATION_CLAIMS_HOST_BINDING", store) do
    rt.write_row(kind: "MemorySupportLink", resource: F.link_body(F.link_id("c1"), R1),
                 idempotency_key: "k-bad4", surface: CLI,
                 binding: { "executor_ref" => "Codex" })
  end
  C.expect_rejected("遠端 surface 被拒", "PMR_SURFACE_FORBIDDEN", store) do
    rt.write_row(kind: "MemorySupportLink", resource: F.link_body(F.link_id("c2"), R1),
                 idempotency_key: "k-bad5", surface: "HTTP_TUNNEL")
  end

  after = store.db.get_first_value("SELECT COUNT(*) FROM memory_rows")
  C.check("被拒絕的寫入完全沒有落地（資料表筆數未變）", "#{before} → #{after}", before == after)

  # --- idempotency 與不可變性（載具＝MemorySupportLink）---
  sup_a = F.link_id("d1")
  sup_b = F.link_id("d2")
  rt.write_row(kind: "MemorySupportLink", resource: F.link_body(sup_a, R2),
               idempotency_key: "k-d1", surface: CLI)
  rt.write_row(kind: "MemorySupportLink", resource: F.link_body(sup_b, R2),
               idempotency_key: "k-d2", supersedes_ref: sup_a, surface: CLI)
  count_before_replay = store.db.get_first_value("SELECT COUNT(*) FROM memory_rows")
  result = rt.write_row(kind: "MemorySupportLink", resource: F.link_body(sup_b, R2),
                        idempotency_key: "k-d2", supersedes_ref: sup_a, surface: CLI)
  count_after_replay = store.db.get_first_value("SELECT COUNT(*) FROM memory_rows")
  C.check("逐欄相同的重放是 no-op（不產生第二列）",
          "replayed=#{result[:replayed]} #{count_before_replay}→#{count_after_replay}",
          result[:replayed] && count_before_replay == count_after_replay)

  C.expect_rejected("同 id 同 key 但改動 supersedes_ref 被拒", "PMR_IN_PLACE_ROW_OVERWRITE", store) do
    rt.write_row(kind: "MemorySupportLink", resource: F.link_body(sup_b, R2),
                 idempotency_key: "k-d2", surface: CLI)
  end
  C.expect_rejected("同一列被第二次取代被拒", "PMR_SUPERSEDES_TARGET_ALREADY_SUPERSEDED", store) do
    rt.write_row(kind: "MemorySupportLink", resource: F.link_body(F.link_id("d3"), R2),
                 idempotency_key: "k-d3", supersedes_ref: sup_a, surface: CLI)
  end

  # --- 資料庫本身擋住改寫與刪除（trigger 層）---
  overwrite_blocked = begin
    store.db.execute("UPDATE memory_rows SET kind='X' WHERE row_id=?", [L1])
    false
  rescue SQLite3::ConstraintException, SQLite3::SQLException => e
    e.message.include?("in_place_record_overwrite")
  end
  erasure_blocked = begin
    store.db.execute("DELETE FROM memory_rows WHERE row_id=?", [L1])
    false
  rescue SQLite3::ConstraintException, SQLite3::SQLException => e
    e.message.include?("history_erasure")
  end
  C.check("資料庫 trigger 擋住 UPDATE（in_place_record_overwrite）", overwrite_blocked, overwrite_blocked)
  C.check("資料庫 trigger 擋住 DELETE（history_erasure）", erasure_blocked, erasure_blocked)

  # --- rollback 實測：交易中途失敗不得留下半套 ---
  count_before_rollback = store.db.get_first_value("SELECT COUNT(*) FROM memory_rows")
  rolled_back = begin
    store.transaction do
      store.db.execute(
        "INSERT INTO memory_rows (row_id, kind, idempotency_key, supersedes_ref, canonical, resource_json, created_at) " \
        "VALUES (?,?,?,?,?,?,?)",
        ["urn:omos:personal-memory:record:01900000-0000-7000-8000-00000000000f", "PersonalMemoryRecord",
         "k-rollback", nil, "{}", "{}", "2026-09-20T09:00:00Z"]
      )
      raise "注入的失敗"
    end
    false
  rescue RuntimeError
    true
  end
  count_after_rollback = store.db.get_first_value("SELECT COUNT(*) FROM memory_rows")
  C.check("交易中途失敗會 rollback，不留半套",
        "#{count_before_rollback} → #{count_after_rollback}",
        rolled_back && count_before_rollback == count_after_rollback)

  # --- closeout 唯一性 ---
  period = "urn:omos:personal-memory:review-period:2026-W38"
  item = "urn:omos:personal-memory:candidate:01900000-0000-7000-8000-0000000000a1"
  rt.commit_closeout(closeout: F.closeout(period, item, "FAILED", "SCHEDULED"), surface: CLI)
  rt.commit_closeout(closeout: F.closeout(period, item, "COMPLETE", "RETRY"), surface: CLI)
  dup_rejected = begin
    rt.commit_closeout(closeout: F.closeout(period, item, "NO_PROMOTION", "RETRY"), surface: CLI)
    false
  rescue OMOS::Runtime::Rejected => e
    e.code == "PMR_CLOSEOUT_FAILS_WEEKLY_CYCLE_CONTRACT"
  end
  terminal_count = store.db.get_first_value(
    "SELECT COUNT(*) FROM closeouts WHERE review_period_id=? AND is_terminal=1", [period]
  )
  C.check("第二次 terminal closeout 被拒", dup_rejected, dup_rejected)
  C.check("資料表中同一 period 只有一筆 terminal", terminal_count, terminal_count == 1)

  drift_rejected = begin
    c = F.closeout(period + "-b", item, "COMPLETE", "SCHEDULED")
    rt.commit_closeout(closeout: c, surface: CLI)
    c2 = F.closeout(period + "-b", item, "COMPLETE", "RETRY")
    c2["item_dispositions"][item]["promotion_idempotency_key"] = "pk-999"
    rt.commit_closeout(closeout: c2, surface: CLI)
    false
  rescue OMOS::Runtime::Rejected => e
    e.code == "PMR_CLOSEOUT_FAILS_WEEKLY_CYCLE_CONTRACT"
  end
  C.check("retry 換掉 promotion identity 被拒", drift_rejected, drift_rejected)

  # --- 證據（附加，不是保護）：journal 過切片 1 的共用 oracle ---
  #
  # 這一段是事後 conformance。真正的保護是上面那些：pre-write 治理判定、
  # SQLite constraint/trigger、rollback 與重啟持久化。
  log = rt.operation_log
  File.write(File.join(dir, "journal.json"), JSON.pretty_generate(log))
  problem = OMOS::Contract.runtime_log_problem(log)
  C.check("真實 journal 通過切片 1 共用 oracle", problem.inspect, problem.nil?)

  # 邊界（Owner 明示）：oracle 不得進入寫入治理路徑。這裡做成機器檢查，
  # 而不是只寫在註解裡——runtime.rb 一旦引用 oracle，這條就會紅。
  runtime_src = RUNTIME_SRC.call
  C.check("寫入路徑未引用 journal oracle",
        runtime_src.include?("LogOracle") || runtime_src.include?("RuntimeLogOracle") ? "有引用" : "無引用",
        !runtime_src.include?("LogOracle") && !runtime_src.include?("RuntimeLogOracle"))

  store.close

  # --- 重啟持久化：全新連線重新開啟，讀得回 ---
  reopened = OMOS::Runtime.open(path)
  # 載具改用 support link：Record 現在建不出來（Owner 裁決一律 fail closed），
  # 而這條驗的是「重開連線讀得回」，與 kind 無關。
  persisted = reopened.store.db.get_first_value("SELECT kind FROM memory_rows WHERE row_id = ?",
                                                [L1])
  version_after = reopened.store.schema_version
  wal_after = reopened.store.journal_mode
  rows_after = reopened.store.rows.size
  reopened.store.close
  C.check("關閉後重新開啟仍讀得回", persisted.to_s, persisted == "MemorySupportLink")
  C.check("重啟後 schema_version 不變", version_after, version_after == "0.1.0")
  C.check("重啟後仍是 WAL", wal_after, wal_after.to_s.casecmp("wal").zero?)
  C.check("重啟後列數一致", rows_after, rows_after == count_after_rollback)
end

C.report!
