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
require "json"
require "set"
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "omos/version_guard"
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


Dir.mktmpdir("omos-3a") do |dir|
  path = File.join(dir, "personal.db")
  rt = OMOS::Runtime.open(path)
  store = rt.store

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
  C.expect_rejected("generic write 不得建立 PersonalMemoryRecord",
                    "PMR_RECORD_REQUIRES_MATERIALIZER", store) do
    rt.write_row(kind: "PersonalMemoryRecord", resource: F.record_body(R1, L1, verification_receipt: Support::Fixtures::FORGED_VERIFICATION_RECEIPT, acceptance_receipt: Support::Fixtures::FORGED_ACCEPTANCE_RECEIPT),
                 idempotency_key: "k-1", surface: CLI)
  end

  # 合法路徑（materializer 專用入口）仍要能寫進去，否則上面那條證明不了
  # 「被擋的是 generic write」而不是「Record 整個寫不進去」。
  rt.write_row_via(via: OMOS::Runtime::MATERIALIZER_VIA,
                   kind: "PersonalMemoryRecord", resource: F.record_body(R1, L1, verification_receipt: Support::Fixtures::FORGED_VERIFICATION_RECEIPT, acceptance_receipt: Support::Fixtures::FORGED_ACCEPTANCE_RECEIPT),
                   idempotency_key: "k-1", surface: CLI)
  row_in_db = store.db.get_first_value("SELECT kind FROM memory_rows WHERE row_id = ?", [R1])
  C.check("經 materializer 入口寫入後以 SELECT 從實際資料表讀回", row_in_db.to_s,
          row_in_db == "PersonalMemoryRecord")
  C.expect_rejected("materializer 入口的 via 不對一律拒絕",
                    "PMR_RECORD_WRITE_VIA_INVALID", store) do
    rt.write_row_via(via: :i_am_the_model, kind: "PersonalMemoryRecord",
                     resource: F.record_body(R2, L2, verification_receipt: Support::Fixtures::FORGED_VERIFICATION_RECEIPT, acceptance_receipt: Support::Fixtures::FORGED_ACCEPTANCE_RECEIPT), idempotency_key: "k-via", surface: CLI)
  end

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
  C.check("public write_row 仍然擋得住 Record（錯碼不得被改掉）",
          File.read(File.join(lib_root, "omos/runtime.rb"))
              .include?("PMR_RECORD_REQUIRES_MATERIALIZER").to_s,
          File.read(File.join(lib_root, "omos/runtime.rb"))
              .include?("PMR_RECORD_REQUIRES_MATERIALIZER"))

  # A2／P1-2：**偽造的 receipt 目前仍會被接受——這是已知缺口，不是通過。**
  #
  # evaluator 第 227／228／247／248 行只做 `present?`，不解析。所以任何非空
  # 字串都算「有 receipt」。A3 落地後這一條必須翻面成「被拒」。
  #
  # 在那之前把它寫成**明確標記的缺口**，而不是讓它安靜地綠：
  # 用的 fixture 常數就叫 FORGED_…，下面這條 check 也直接說它是缺口。
  # 先建一條指向 R3 的合法 support link，確保被拒時只可能是 receipt 的事。
  r_forge = "urn:omos:personal-memory:record:01900000-0000-7000-8000-0000000000f1"
  l_forge = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000f2"
  rt.write_row(kind: "MemorySupportLink", resource: F.link_body(l_forge, r_forge),
               idempotency_key: "k-l-forge", surface: CLI)
  forged_result = begin
    rt.write_row_via(via: OMOS::Runtime::MATERIALIZER_VIA, kind: "PersonalMemoryRecord",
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

  C.check("【已知缺口 A3 未完成】偽造 receipt 目前仍被接受（evaluator 只做 present?）",
          forged_result, forged_result == "ACCEPTED")
  C.check("支撐上一條的事實：evaluator 對 receipt 只做 present? 不解析",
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
  # mcp_server.rb 不得自己重做 tuple filter（那會是第二份 authority）
  mcp_src = File.read(File.join(__dir__, "..", "lib", "omos", "mcp_server.rb"))
  C.check("R5 mcp_server.rb 不得自己比對 tuple（projection 只留在 Runtime）",
          mcp_src.scan(/employee_owner_ref|tenant_id/).uniq.inspect,
          !mcp_src.match?(/employee_owner_ref|tenant_id/))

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

  # --- 治理：被拒絕的寫入不得落地（直接查資料表）---
  before = store.db.get_first_value("SELECT COUNT(*) FROM memory_rows")

  C.expect_rejected("無 support link 的本體被拒", "PMR_ROW_RESOURCE_FAILS_RESOURCE_CONTRACT", store) do
    body = F.record_body(R2, L2, verification_receipt: Support::Fixtures::FORGED_VERIFICATION_RECEIPT, acceptance_receipt: Support::Fixtures::FORGED_ACCEPTANCE_RECEIPT).merge("support_link_refs" => [])
    rt.write_row_via(via: OMOS::Runtime::MATERIALIZER_VIA, kind: "PersonalMemoryRecord", resource: body, idempotency_key: "k-bad1", surface: CLI)
  end
  C.expect_rejected("未驗證／未接受的本體被拒", "PMR_ROW_RESOURCE_FAILS_RESOURCE_CONTRACT", store) do
    body = F.record_body(R2, L1, verification_receipt: Support::Fixtures::FORGED_VERIFICATION_RECEIPT, acceptance_receipt: Support::Fixtures::FORGED_ACCEPTANCE_RECEIPT)
    body["governance"] = body["governance"].merge("verification_status" => "NOT_CHECKED")
    rt.write_row_via(via: OMOS::Runtime::MATERIALIZER_VIA, kind: "PersonalMemoryRecord", resource: body, idempotency_key: "k-bad2", surface: CLI)
  end
  C.expect_rejected("非 UUIDv7 的 row id 被拒", "PMR_ROW_ID_NOT_MATCHING_ID_TEMPLATE", store) do
    bad = "urn:omos:personal-memory:record:01900000-0000-4000-8000-000000000009"
    rt.write_row_via(via: OMOS::Runtime::MATERIALIZER_VIA, kind: "PersonalMemoryRecord", resource: F.record_body(bad, L1, verification_receipt: Support::Fixtures::FORGED_VERIFICATION_RECEIPT, acceptance_receipt: Support::Fixtures::FORGED_ACCEPTANCE_RECEIPT), idempotency_key: "k-bad3", surface: CLI)
  end
  C.expect_rejected("CLI 宣稱 host binding 被拒", "PMR_CLI_OPERATION_CLAIMS_HOST_BINDING", store) do
    rt.write_row_via(via: OMOS::Runtime::MATERIALIZER_VIA, kind: "PersonalMemoryRecord", resource: F.record_body(R2, L1, verification_receipt: Support::Fixtures::FORGED_VERIFICATION_RECEIPT, acceptance_receipt: Support::Fixtures::FORGED_ACCEPTANCE_RECEIPT), idempotency_key: "k-bad4",
                 surface: CLI, binding: { "executor_ref" => "Codex" })
  end
  C.expect_rejected("遠端 surface 被拒", "PMR_SURFACE_FORBIDDEN", store) do
    rt.write_row_via(via: OMOS::Runtime::MATERIALIZER_VIA, kind: "PersonalMemoryRecord", resource: F.record_body(R2, L1, verification_receipt: Support::Fixtures::FORGED_VERIFICATION_RECEIPT, acceptance_receipt: Support::Fixtures::FORGED_ACCEPTANCE_RECEIPT), idempotency_key: "k-bad5",
                 surface: "HTTP_TUNNEL")
  end

  after = store.db.get_first_value("SELECT COUNT(*) FROM memory_rows")
  C.check("被拒絕的寫入完全沒有落地（資料表筆數未變）", "#{before} → #{after}", before == after)

  # --- idempotency 與不可變性 ---
  rt.write_row(kind: "MemorySupportLink", resource: F.link_body(L2, R2), idempotency_key: "k-l2", surface: CLI)
  rt.write_row_via(via: OMOS::Runtime::MATERIALIZER_VIA, kind: "PersonalMemoryRecord", resource: F.record_body(R2, L2, verification_receipt: Support::Fixtures::FORGED_VERIFICATION_RECEIPT, acceptance_receipt: Support::Fixtures::FORGED_ACCEPTANCE_RECEIPT), idempotency_key: "k-2",
               supersedes_ref: R1, surface: CLI)
  count_before_replay = store.db.get_first_value("SELECT COUNT(*) FROM memory_rows")
  result = rt.write_row_via(via: OMOS::Runtime::MATERIALIZER_VIA, kind: "PersonalMemoryRecord", resource: F.record_body(R2, L2, verification_receipt: Support::Fixtures::FORGED_VERIFICATION_RECEIPT, acceptance_receipt: Support::Fixtures::FORGED_ACCEPTANCE_RECEIPT), idempotency_key: "k-2",
                        supersedes_ref: R1, surface: CLI)
  count_after_replay = store.db.get_first_value("SELECT COUNT(*) FROM memory_rows")
  C.check("逐欄相同的重放是 no-op（不產生第二列）",
        "replayed=#{result[:replayed]} #{count_before_replay}→#{count_after_replay}",
        result[:replayed] && count_before_replay == count_after_replay)

  C.expect_rejected("同 id 同 key 但改動 supersedes_ref 被拒", "PMR_IN_PLACE_ROW_OVERWRITE", store) do
    rt.write_row_via(via: OMOS::Runtime::MATERIALIZER_VIA, kind: "PersonalMemoryRecord", resource: F.record_body(R2, L2, verification_receipt: Support::Fixtures::FORGED_VERIFICATION_RECEIPT, acceptance_receipt: Support::Fixtures::FORGED_ACCEPTANCE_RECEIPT), idempotency_key: "k-2", surface: CLI)
  end
  # 先把合法的 support link 寫進去（這一筆本來就該落地），
  # 再單獨驗「第二次取代」那一筆被拒且不落地——共用的 expect_rejected 會
  # 同時斷言資料表筆數不變，所以合法寫入不能放在 block 內。
  rt.write_row(kind: "MemorySupportLink", resource: F.link_body(L3, R3), idempotency_key: "k-l3", surface: CLI)
  C.expect_rejected("同一列被第二次取代被拒", "PMR_SUPERSEDES_TARGET_ALREADY_SUPERSEDED", store) do
    rt.write_row_via(via: OMOS::Runtime::MATERIALIZER_VIA, kind: "PersonalMemoryRecord", resource: F.record_body(R3, L3, verification_receipt: Support::Fixtures::FORGED_VERIFICATION_RECEIPT, acceptance_receipt: Support::Fixtures::FORGED_ACCEPTANCE_RECEIPT),
                 idempotency_key: "k-3", supersedes_ref: R1, surface: CLI)
  end

  # --- 資料庫本身擋住改寫與刪除（trigger 層）---
  overwrite_blocked = begin
    store.db.execute("UPDATE memory_rows SET kind='X' WHERE row_id=?", [R1])
    false
  rescue SQLite3::ConstraintException, SQLite3::SQLException => e
    e.message.include?("in_place_record_overwrite")
  end
  erasure_blocked = begin
    store.db.execute("DELETE FROM memory_rows WHERE row_id=?", [R1])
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
  runtime_src = File.read(File.expand_path("../lib/omos/runtime.rb", __dir__))
  C.check("寫入路徑未引用 journal oracle",
        runtime_src.include?("LogOracle") || runtime_src.include?("RuntimeLogOracle") ? "有引用" : "無引用",
        !runtime_src.include?("LogOracle") && !runtime_src.include?("RuntimeLogOracle"))

  store.close

  # --- 重啟持久化：全新連線重新開啟，讀得回 ---
  reopened = OMOS::Runtime.open(path)
  persisted = reopened.store.db.get_first_value("SELECT kind FROM memory_rows WHERE row_id = ?", [R2])
  version_after = reopened.store.schema_version
  wal_after = reopened.store.journal_mode
  rows_after = reopened.store.rows.size
  reopened.store.close
  C.check("關閉後重新開啟仍讀得回", persisted.to_s, persisted == "PersonalMemoryRecord")
  C.check("重啟後 schema_version 不變", version_after, version_after == "0.1.0")
  C.check("重啟後仍是 WAL", wal_after, wal_after.to_s.casecmp("wal").zero?)
  C.check("重啟後列數一致", rows_after, rows_after == count_after_rollback)
end

C.report!
