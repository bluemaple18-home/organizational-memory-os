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

  # --- A-seam：先權限、逐列過濾、才回內容 ---
  #
  # B1 要的控制點在 Runtime，不在 mcp_server。這一組守的是：
  #   · 權限判定在取資料**之前**
  #   · 逐列過濾（稽核報告指出現況只有 binding check，沒有 row-level filter）
  #   · 不可讀的列**完全不出現**，不回「有但沒權限」——那本身就是洩漏
  mcp_binding = { "executor_ref" => "Claude Code", "executor_session_ref" => "s-seam",
                  "cwd" => dir, "project_ref" => "urn:omos:project:omos",
                  "effective_scope" => "SELF_ONLY" }
  seam_rows = rt.read_rows_with_content(surface: OMOS::Runtime::SURFACES[:mcp], owner: F::EMP, binding: mcp_binding)
  C.check("A-seam 回得出內容（不只 kind 與 row_id）",
          seam_rows.first&.keys&.sort&.inspect,
          !seam_rows.empty? && seam_rows.first.key?(:resource) &&
          seam_rows.first[:resource].is_a?(Hash))
  C.check("A-seam 的授權在取資料之前（surface 不合法時連 store 都不碰）",
          (begin
            rt.read_rows_with_content(surface: "REMOTE_HTTP", owner: F::EMP, binding: mcp_binding)
            "沒擋"
          rescue OMOS::Runtime::Rejected => e
            e.message[0, 40]
          end),
          (begin
            rt.read_rows_with_content(surface: "REMOTE_HTTP", owner: F::EMP, binding: mcp_binding)
            false
          rescue OMOS::Runtime::Rejected
            true
          end))

  # 逐列過濾：別人的 SELF_ONLY 不得出現
  other = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000e1"
  other_target = "urn:omos:personal-memory:record:01900000-0000-7000-8000-0000000000e2"
  rt.write_row(kind: "MemorySupportLink",
               resource: F.link_body(other, other_target)
                          .merge("employee_owner_ref" => "urn:omos:employee:someone-else",
                                 "visibility_scope" => "SELF_ONLY"),
               idempotency_key: "k-other", surface: CLI)
  after = rt.read_rows_with_content(surface: OMOS::Runtime::SURFACES[:mcp], owner: F::EMP, binding: mcp_binding)
  C.check("別人的 SELF_ONLY 列不得出現在我的讀取結果裡",
          after.map { |r| r[:row_id] }.include?(other).to_s,
          !after.map { |r| r[:row_id] }.include?(other))
  C.check("不可讀的列是完全不出現，不是回「有但沒權限」",
          after.count { |r| r[:resource].nil? || r[:resource].empty? }.to_s,
          after.none? { |r| r[:resource].nil? || r[:resource].empty? })

  # fail closed：沒宣告 visibility_scope 的列不可讀
  noscope = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000e3"
  noscope_t = "urn:omos:personal-memory:record:01900000-0000-7000-8000-0000000000e4"
  rt.write_row(kind: "MemorySupportLink", resource: F.link_body(noscope, noscope_t),
               idempotency_key: "k-noscope", surface: CLI)
  C.check("沒宣告 visibility_scope 的列一律不可讀（fail closed，不是預設公開）",
          rt.read_rows_with_content(surface: OMOS::Runtime::SURFACES[:mcp], owner: F::EMP, binding: mcp_binding)
            .map { |r| r[:row_id] }.include?(noscope).to_s,
          !rt.read_rows_with_content(surface: OMOS::Runtime::SURFACES[:mcp], owner: F::EMP, binding: mcp_binding)
             .map { |r| r[:row_id] }.include?(noscope))
  # readers 必須**從契約讀**，不得寫死。
  #
  # 只測 SELF_ONLY 的話，寫死 ["employee_owner"] 的版本答案剛好一樣（假綠）。
  # 三個 scope 一起比對才分得出來。
  expected_readers = {
    "SELF_ONLY" => %w[employee_owner],
    "EMPLOYEE_AND_POLICY_SYSTEM" => %w[employee_owner policy_bound_system],
    "WORK_CONTEXT_PARTICIPANTS" => %w[employee_owner source_acl_participants
                                      assigned_reviewer_when_needed]
  }
  readers_mismatch = expected_readers.reject do |sc, want|
    OMOS::Contract.readers_for(sc) == want
  end
  C.check("readers 逐一來自契約的 visibility_scopes（不得寫死）",
          readers_mismatch.keys.inspect, readers_mismatch.empty?)
  C.check("未知 scope 的 readers 為空集合（呼叫端因此 fail closed）",
          OMOS::Contract.readers_for("NO_SUCH_SCOPE").inspect,
          OMOS::Contract.readers_for("NO_SUCH_SCOPE").empty?)
  # ownership mode → visibility scope 的映射也要讀契約
  C.check("mode→scope 映射讀契約（EMPLOYEE_PRIVATE→SELF_ONLY）",
          OMOS::Contract.visibility_scope_of("EMPLOYEE_PRIVATE").to_s,
          OMOS::Contract.visibility_scope_of("EMPLOYEE_PRIVATE") == "SELF_ONLY" &&
          OMOS::Contract.visibility_scope_of("SHARED_WORK_CONTEXT") == "WORK_CONTEXT_PARTICIPANTS" &&
          OMOS::Contract.visibility_scope_of("SELF_ONLY") == "SELF_ONLY" &&
          OMOS::Contract.visibility_scope_of("亂寫的").nil?)

  # 非法 scope 在 authorize! 就被擋下——比逐列過濾更早，這樣更好。
  C.expect_rejected("未知的 effective_scope 在授權階段就被擋（早於取資料）",
                    "PMR_HOST_BINDING_EFFECTIVE_SCOPE_NOT_VISIBILITY_SCOPE", store) do
    rt.read_rows_with_content(surface: OMOS::Runtime::SURFACES[:mcp], owner: F::EMP,
                              binding: mcp_binding.merge("effective_scope" => "NO_SUCH_SCOPE"))
  end
  C.expect_rejected("owner 缺漏一律拒絕（不得匿名讀取）",
                    "PMR_READ_OWNER_REQUIRED", store) do
    rt.read_rows_with_content(surface: OMOS::Runtime::SURFACES[:mcp], owner: nil,
                              binding: mcp_binding)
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
