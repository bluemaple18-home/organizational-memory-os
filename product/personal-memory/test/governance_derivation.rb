# frozen_string_literal: true

# 列上的 governance 配對必須由 `applicability.scope_mode` 依契約推導。
#
# ## 修前的狀況
#
# 產品寫死 `ownership_mode=EMPLOYEE_OWNED`、`visibility_scope=EMPLOYEE_PRIVATE`：
#
#   EMPLOYEE_OWNED      **不在任何宣告的詞彙裡**（ownership_modes 是
#                       EMPLOYEE_CONTROLLED／COMPANY_MANAGED_EMPLOYEE_CONTEXT／
#                       JOINT_WORK_CONTEXT）
#   EMPLOYEE_PRIVATE    是 mode_definitions 的**鍵**，不是 visibility scope
#                       （那組是 SELF_ONLY／EMPLOYEE_AND_POLICY_SYSTEM／
#                       WORK_CONTEXT_PARTICIPANTS）
#
# 而且**沒有任何 validator 檢查過這兩個欄位的值**，同時
# `minimal_evidence_package_shape` 早就在比對 mode_definitions 的映射——
# 一個 validator 假設了推導，寫入端卻沒做。
#
# ## 最關鍵的一條測試
#
# `test_a_legacy_row_is_still_recallable`：store 是 append-only、
# `in_place_record_overwrite` 又是 forbidden，所以修前寫入的列**永遠**帶舊值。
# 若讀取端改成比配對，使用者真實存過的記憶會突然召不回來。

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "minitest/autorun"
require "tmpdir"
require "json"
require "sqlite3"
require "omos/runtime"
require "omos/inbox"

class GovernanceDerivationTest < Minitest::Test
  S = "LOCAL_CLI"
  OWNER = "urn:omos:employee:matt"
  TENANT = "t-x"

  def with_candidate
    Dir.mktmpdir do |dir|
      path = File.join(dir, "personal.db")
      rt = OMOS::Runtime.open(path)
      src = File.join(dir, "n.md")
      File.write(src, "# 改用 WAL\n\n備份要帶走 -wal。\n")
      OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                        owner_ref: OWNER, tenant_id: TENANT, surface: S)
      row = rt.read_rows(surface: S).find { |r| r[:kind] == "PersonalMemoryCandidate" }
      yield rt, path, row, dir
    end
  end

  def recall_request
    { "intent" => "WAL 備份",
      "requester_identity" => { "employee_owner_ref" => OWNER, "tenant_id" => TENANT },
      "requester_scope" => "EMPLOYEE_PRIVATE",
      "ownership_mode" => OMOS::Recall.supported_ownership_mode,
      "visibility_scope" => OMOS::Recall.supported_visibility_scope,
      "context_budget" => 4000 }
  end

  # --- 新寫入的值是正規的 -----------------------------------------------

  def test_a_new_row_carries_the_derived_pair
    with_candidate do |_rt, path, row, _dir|
      g = row[:resource]["governance"]
      mode = OMOS::Contract.spec.dig("ownership_visibility_contract",
                                     "mode_definitions", "EMPLOYEE_PRIVATE")
      assert_equal mode.fetch("ownership_mode"), g["ownership_mode"]
      assert_equal mode.fetch("visibility_scope"), g["visibility_scope"]

      # 具體值也寫出來，這樣改契約時這條會跟著紅（而不是靜默跟著變）。
      assert_equal "EMPLOYEE_CONTROLLED", g["ownership_mode"]
      assert_equal "SELF_ONLY", g["visibility_scope"]
      # 從資料庫直接確認，不看回傳值。
      assert_equal "SELF_ONLY",
                   JSON.parse(SQLite3::Database.new(path, readonly: true)
                     .get_first_value("SELECT resource_json FROM memory_rows WHERE row_id = ?",
                                      [row[:row_id]]))["governance"]["visibility_scope"]
    end
  end

  def test_the_product_does_not_hardcode_the_pair_anywhere
    lib = File.expand_path("../lib/omos", __dir__)
    # runtime 本體與切片也要掃：升格時 build_record 會寫 governance 配對，
    # 那段程式碼在 runtime/acceptance_slice.rb。
    files = %w[inbox.rb recall.rb cli.rb mcp_server.rb runtime.rb] +
            Dir[File.join(lib, "runtime/*.rb")].sort.map { |f| f.sub("#{lib}/", "") }
    files.each do |file|
      code = File.read(File.join(lib, file))
                 .lines.reject { |l| l.strip.start_with?("#") }.join
      refute_match(/"EMPLOYEE_OWNED"/, code,
                   "#{file} 不得寫死 EMPLOYEE_OWNED——那個值不在任何宣告的詞彙裡")
      refute_match(/"visibility_scope"\s*=>\s*"EMPLOYEE_PRIVATE"/, code,
                   "#{file} 不得把 mode 的名字當 visibility_scope")
    end
  end

  # --- 配對與 scope_mode 不符 → 寫入被拒 --------------------------------

  def test_a_row_whose_pair_disagrees_with_its_scope_mode_is_rejected
    with_candidate do |rt, _path, row, _dir|
      bad = row[:resource].dup
      bad["candidate_id"] = row[:resource]["candidate_id"]
      bad["governance"] = bad["governance"].merge("visibility_scope" => "WORK_CONTEXT_PARTICIPANTS")
      problems = OMOS::Contract.resource_problem("PersonalMemoryCandidate", bad,
                                                 rt.read_rows(surface: S))
      refute_nil problems, "配對與 scope_mode 不符必須被拒"
      assert_match(/visibility_scope/, problems.join(" "))
    end
  end

  def test_an_unknown_scope_mode_is_rejected
    with_candidate do |rt, _path, row, _dir|
      bad = row[:resource].dup
      bad["applicability"] = bad["applicability"].merge("scope_mode" => "NOT_A_MODE")
      problems = OMOS::Contract.resource_problem("PersonalMemoryCandidate", bad,
                                                 rt.read_rows(surface: S))
      refute_nil problems
      assert_match(/scope_mode/, problems.join(" "))
    end
  end

  # --- 最關鍵：舊列仍然召得回來 -----------------------------------------

  def test_a_legacy_row_is_still_recallable
    with_candidate do |rt, path, row, _dir|
      # 前置條件：改之前召得回來。
      assert_equal 1, rt.recall(request: recall_request, surface: S)["selected_memories"].size

      # 把那一列改回**修前的舊值**，模擬推導規則之前寫入的列。
      #
      # store 有 trigger 擋 UPDATE（那是對的），所以這裡先拆掉 trigger——
      # **這是 fixture 手術，不是產品路徑**。真實的舊列是修前的產品寫下的，
      # 不需要任何手術就長這樣。
      legacy = row[:resource].dup
      legacy["governance"] = legacy["governance"].merge(
        "ownership_mode" => "EMPLOYEE_OWNED", "visibility_scope" => "EMPLOYEE_PRIVATE"
      )
      rt.store.close
      db = SQLite3::Database.new(path)
      begin
        db.execute("SELECT name FROM sqlite_master WHERE type='trigger'").flatten
          .each { |t| db.execute("DROP TRIGGER #{t}") }
        db.execute("UPDATE memory_rows SET resource_json = ? WHERE row_id = ?",
                   [JSON.generate(legacy), row[:row_id]])
      ensure
        db.close
      end

      fresh = OMOS::Runtime.open(path)
      begin
        stored = fresh.read_rows(surface: S).find { |r| r[:row_id] == row[:row_id] }
        # 前置條件：它真的是舊格式，否則這條測不到相容性。
        assert_equal "EMPLOYEE_OWNED", stored[:resource]["governance"]["ownership_mode"]
        assert_equal "EMPLOYEE_PRIVATE", stored[:resource]["governance"]["visibility_scope"]

        pack = fresh.recall(request: recall_request, surface: S)
        assert_equal 1, pack["selected_memories"].size,
                     "舊格式的列必須仍然召得回來——使用者真實存過的記憶不得消失"
        assert_equal row[:row_id], pack["selected_memories"].first["memory_ref"]
      ensure
        fresh.store.close
      end
    end
  end

  # 讀取端是比 scope_mode，不是比配對——不得退回「同時接受兩套詞彙」。
  def test_the_read_path_gates_on_scope_mode_not_on_the_stored_pair
    code = File.read(File.expand_path("../lib/omos/recall.rb", __dir__))
    body = code[/def owned_by\?.*?\n    end\n/m]
    refute_nil body, "找不到 owned_by?——枚舉本身壞了"
    assert_includes body, 'resource.dig("applicability", "scope_mode")',
                    "讀取端必須比從來沒漂移過的 scope_mode"
    refute_match(/g\["ownership_mode"\]/, body,
                 "不得比列上的配對——那會讓舊列突然召不回來")
  end
end
