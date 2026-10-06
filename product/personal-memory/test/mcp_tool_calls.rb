# frozen_string_literal: true

# **真的呼叫每一支新加的 MCP 工具。**
#
# ## 為什麼有這一支
#
# 召回那一輪的 review NO_GO P1-1：`RecallTool` 讀了兩個**不存在的 binding
# 鍵**，所以每一次真的 MCP 召回都以「request 缺 requester_scope」失敗——
# 而既有的 3b 只斷言工具出現在 `tools/list`，從來沒有呼叫過它。
#
# 那是同一個根因在這個 session 的第三次（前兩次是 repair-01 的 P1-1 與 P1-3）。
# 依 Hard Stop 規則不再補第四個同形狀的修法，而是：
#
#   1. `test/surface_coverage.rb` 用枚舉保證「每一支工具都被真的呼叫過」
#   2. 這一支提供那些呼叫
#
# 所以這裡**不是**在測商業邏輯（那在 verification_seam／promotion_to_record／
# recall_bounded），而是在證明**真的 MCP 路徑走得通**：參數名對、身分取得對、
# 回傳解析得開。

require "json"
require "sqlite3"
require "tmpdir"
require "fileutils"
require "open3"
require "rbconfig"
require "minitest/autorun"
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require_relative "support"
require "omos/runtime"
require "omos/inbox"
require "omos/recall"

class MCPToolCallsTest < Minitest::Test
  def with_mcp
    Dir.mktmpdir do |dir|
      store = File.join(dir, "personal.db")
      proj = File.join(dir, "projA")
      state_dir = File.join(dir, "state")
      hook_home = File.join(dir, "hook-home")
      FileUtils.mkdir_p([proj, hook_home])
      home = Support::FakeHome.seed_install_receipt(hook_home)

      sid = "claude-session-tools"
      _out, _err, st = Support.run_session_start(
        host: "Claude Code", session_id: sid, cwd: proj, state_dir: state_dir, home: hook_home
      )
      assert st.success?, "前置條件：SessionStart hook 要成功"

      client = Support::MCPClient.new(store, home: home, host: "Claude Code", cwd: proj,
                                             state_dir: state_dir, session_id: sid)
      begin
        yield client, store, dir, home
      ensure
        client.close if client.respond_to?(:close)
      end
    end
  end

  # install receipt 的身分必須與我們種進 store 的列一致，否則權限決定
  # 當然撈不到東西——那會變成假的綠燈。
  def identity_of(home)
    JSON.parse(File.read(File.join(home, ".omos", "personal-memory", "install-receipt.json")))
        .fetch("personal_identity")
  rescue StandardError
    nil
  end

  def seed_candidate(store, home)
    identity = identity_of(home)
    refute_nil identity, "沙箱的 install receipt 必須有 personal_identity"

    rt = OMOS::Runtime.open(store)
    src = File.join(File.dirname(store), "note.md")
    File.write(src, "# 改用 WAL\n\n備份時 -wal 與 -shm 要一起帶走。\n")
    OMOS::Inbox.import(rt, store, src, memory_kind: "DECISION",
                                       owner_ref: identity["employee_owner_ref"],
                                       tenant_id: identity["tenant_id"],
                                       surface: "LOCAL_CLI")
    cand = rt.read_rows(surface: "LOCAL_CLI")
             .find { |r| r[:kind] == "PersonalMemoryCandidate" }[:row_id]
    rt.store.close
    cand
  end

  # --- 召回 -------------------------------------------------------------

  def test_recall_tool_actually_returns_a_pack
    with_mcp do |client, store, _dir, home|
      seed_candidate(store, home)
      _res, pack = client.call_tool("personal_memory_recall", { "intent" => "WAL 備份" })

      assert_kind_of Hash, pack, "召回應回一個 pack，實際：#{pack.inspect[0, 120]}"
      refute_equal "REFUSED", pack["status"], "召回被拒：#{pack.inspect[0, 160]}"
      assert_equal 1, pack["selected_memories"].size
      assert_includes pack["selected_memories"].first["content"], "WAL"
      assert_equal true, pack["permission_decision_before_selection"]
    end
  end

  # 產品上限有**兩層**都在擋，兩層都要驗：
  #   ① MCP schema 的 maximum——呼叫端連送都送不進來
  #   ② Runtime 的 request_problem——繞過 schema（例如直接呼叫 Runtime）也擋
  # 只驗其中一層的話，拿掉另一層不會轉紅。
  def test_the_mcp_schema_itself_rejects_a_budget_above_the_ceiling
    with_mcp do |client, store, _dir, home|
      seed_candidate(store, home)
      _res, out = client.call_tool("personal_memory_recall",
                                   { "intent" => "DECISION",
                                     "context_budget" => 1_000_000_000 })
      assert_match(/greater than: #{OMOS::Recall::MAX_CONTEXT_BUDGET}/, out.to_s,
                   "schema 應該在送達 Runtime 之前就擋掉：#{out.inspect[0, 160]}")
    end
  end

  def test_the_schema_advertises_the_ceiling_so_callers_can_see_it
    with_mcp do |client, _store, _dir, _home|
      tools = client.rpc("tools/list")
      recall = (tools&.dig("result", "tools") || []).find { |t| t["name"] == "personal_memory_recall" }
      refute_nil recall
      assert_equal OMOS::Recall::MAX_CONTEXT_BUDGET,
                   recall.dig("inputSchema", "properties", "context_budget", "maximum")
    end
  end

  # 大量短內容不得產生超大回覆——**走真的 MCP**，不是直接呼叫 Runtime。
  # reviewer 的原始反例就是從這一側來的（報 used=10000/20000、實際 5.3 MB）。
  def test_many_tiny_memories_do_not_produce_an_oversized_mcp_reply
    with_mcp do |client, store, dir, home|
      identity = identity_of(home)
      rt = OMOS::Runtime.open(store)
      200.times do |i|
        src = File.join(dir, "n#{i}.md")
        File.write(src, "# 知識 #{i}\n\n知識\n")
        OMOS::Inbox.import(rt, store, src, memory_kind: "DECISION",
                                           owner_ref: identity["employee_owner_ref"],
                                           tenant_id: identity["tenant_id"],
                                           surface: "LOCAL_CLI")
      end
      rt.store.close

      _res, pack = client.call_tool("personal_memory_recall",
                                    { "intent" => "知識",
                                      "context_budget" => OMOS::Recall::MAX_CONTEXT_BUDGET })
      refute_equal "REJECTED", pack["status"], pack.inspect[0, 160]

      bytes = JSON.generate(pack).bytesize
      assert_operator bytes, :<=, OMOS::Recall::MAX_PACK_BYTES,
                      "MCP 回覆完整序列化 #{bytes} bytes，超過產品上限"
      assert_operator pack["selected_memories"].size, :<=, OMOS::Recall::MAX_SELECTED_MEMORIES
      assert_operator pack["permission_decision_covered_memory_refs"].size, :<=,
                      OMOS::Recall::MAX_COVERED_REFS_EMITTED
      assert_equal 200, pack["permission_decision_covered_count"]
    end
  end

  # **位元組上限單獨承重**的案例。
  #
  # 上面那條（200 筆兩字）其實是被**筆數上限**擋住的，位元組上限沒被觸發——
  # 我原本寫完就說「MCP 側也證明了」，但變異測試顯示拿掉位元組迴圈它仍然
  # 全綠，所以那是過度宣稱。這一條用「筆數在上限內、但中文內容讓序列化超標」
  # 把位元組那一道單獨逼出來（UTF-8 下一個中文字三個 byte，所以字元數還在
  # budget 內、位元組已經爆）。
  def test_the_byte_ceiling_alone_also_bounds_the_mcp_reply
    with_mcp do |client, store, dir, home|
      identity = identity_of(home)
      rt = OMOS::Runtime.open(store)
      20.times do |i|
        src = File.join(dir, "big#{i}.md")
        File.write(src, "# 知識 #{i}\n\n#{"知識" * 500}\n")
        OMOS::Inbox.import(rt, store, src, memory_kind: "DECISION",
                                           owner_ref: identity["employee_owner_ref"],
                                           tenant_id: identity["tenant_id"],
                                           surface: "LOCAL_CLI")
      end
      rt.store.close

      _res, pack = client.call_tool("personal_memory_recall",
                                    { "intent" => "知識",
                                      "context_budget" => OMOS::Recall::MAX_CONTEXT_BUDGET })
      refute_equal "REJECTED", pack["status"], pack.inspect[0, 160]

      bytes = JSON.generate(pack).bytesize
      assert_operator bytes, :<=, OMOS::Recall::MAX_PACK_BYTES,
                      "MCP 回覆 #{bytes} bytes 超過上限——位元組那一道沒生效"
      # 筆數還在上限內，所以擋住它的只能是位元組那一道。
      assert_operator pack["selected_memories"].size, :<, OMOS::Recall::MAX_SELECTED_MEMORIES,
                      "這個案例必須是位元組上限先擋，否則它證明不了那一道"
    end
  end

  # --- 升格三支 ---------------------------------------------------------

  def test_verify_tool_actually_issues_a_receipt
    with_mcp do |client, store, _dir, home|
      cand = seed_candidate(store, home)
      _res, receipt = client.call_tool("personal_memory_verify",
                                       { "candidate_ref" => cand })

      refute_equal "REFUSED", receipt["status"], receipt.inspect[0, 160]
      assert_equal "PASS", receipt["verification_status"]
      refute_empty receipt["checks"]
    end
  end

  def test_acceptance_question_tool_returns_the_official_question
    with_mcp do |client, store, _dir, home|
      cand = seed_candidate(store, home)
      _res, receipt = client.call_tool("personal_memory_verify", { "candidate_ref" => cand })
      _res2, asked = client.call_tool(
        "personal_memory_acceptance_question",
        { "candidate_ref" => cand, "verification_receipt_ref" => receipt["receipt_id"] }
      )

      refute_equal "REFUSED", asked["status"], asked.inspect[0, 160]
      assert_includes asked["question"], cand, "問句必須指名這一筆"
      refute_nil asked["content"], "必須把要採納的內容一起給出來"
    end
  end

  def test_accept_tool_promotes_only_through_the_official_question
    with_mcp do |client, store, _dir, home|
      cand = seed_candidate(store, home)
      _res, receipt = client.call_tool("personal_memory_verify", { "candidate_ref" => cand })

      # 先試跳過 ask——應被拒。
      _r1, skipped = client.call_tool(
        "personal_memory_accept",
        { "candidate_ref" => cand, "verification_receipt_ref" => receipt["receipt_id"],
          "question" => "要把這筆正式收進你的記憶嗎？［#{cand}］",
          "answer" => "好", "decision" => "ACCEPTED" }
      )
      assert_equal "REJECTED", skipped["status"], "跳過 ask 必須被拒：#{skipped.inspect[0, 160]}"
      assert_equal "PMR_ACCEPTANCE_WITHOUT_RECORDED_REQUEST", skipped["code"]

      # 正式流程。
      _r2, asked = client.call_tool(
        "personal_memory_acceptance_question",
        { "candidate_ref" => cand, "verification_receipt_ref" => receipt["receipt_id"] }
      )
      _r3, out = client.call_tool(
        "personal_memory_accept",
        { "candidate_ref" => cand, "verification_receipt_ref" => receipt["receipt_id"],
          "question" => asked["question"], "answer" => "好，留著", "decision" => "ACCEPTED" }
      )

      refute_equal "REFUSED", out["status"], out.inspect[0, 160]
      assert_equal true, out["promoted"]
      refute_nil out["record_id"]
    end
  end

  # --- 更正四支（SSP-293）-----------------------------------------------
  #
  # 與升格那四支同一個理由：`surface_coverage` 要求每一支都被**真的呼叫**過，
  # 否則「工具存在但參數讀錯」會全綠通過（召回卡的 P1-1 就是那樣）。

  def test_the_correction_tools_run_end_to_end_through_mcp
    with_mcp do |client, store, dir, home|
      cand = seed_candidate(store, home)

      # 先升格成記憶，才有東西可以更正。
      _r1, receipt = client.call_tool("personal_memory_verify", { "candidate_ref" => cand })
      _r2, asked = client.call_tool(
        "personal_memory_acceptance_question",
        { "candidate_ref" => cand, "verification_receipt_ref" => receipt["receipt_id"] }
      )
      _r3, promoted = client.call_tool(
        "personal_memory_accept",
        { "candidate_ref" => cand, "verification_receipt_ref" => receipt["receipt_id"],
          "question" => asked["question"], "answer" => "好", "decision" => "ACCEPTED" }
      )
      record_ref = promoted["record_id"]
      refute_nil record_ref, "前置條件：要先有一筆記憶"

      evidence = JSON.parse(File.read(
        Dir.glob(File.join(File.dirname(store), "evidence", "*", "envelope.json")).first
      ))["evidence_ref"]

      _r4, proposal = client.call_tool(
        "personal_memory_propose_correction",
        { "target_record_ref" => record_ref, "correction_kind" => "INVALIDATE",
          "evidence_refs" => [evidence] }
      )
      refute_equal "REJECTED", proposal["status"], proposal.inspect[0, 160]
      refute_nil proposal["proposal_id"]

      _r5, verified = client.call_tool(
        "personal_memory_verify_correction", { "proposal_ref" => proposal["proposal_id"] }
      )
      assert_equal "PASS", verified["verification_status"], verified.inspect[0, 160]

      _r6, question = client.call_tool(
        "personal_memory_correction_question",
        { "proposal_ref" => proposal["proposal_id"],
          "verification_receipt_ref" => verified["receipt_id"] }
      )
      assert_includes question["question"], proposal["proposal_id"],
                      "問句必須指名這一次更正"

      _r7, applied = client.call_tool(
        "personal_memory_apply_correction",
        { "proposal_ref" => proposal["proposal_id"],
          "verification_receipt_ref" => verified["receipt_id"],
          "question" => question["question"], "answer" => "對，記錯了",
          "decision" => "ACCEPTED" }
      )
      refute_equal "REJECTED", applied["status"], applied.inspect[0, 160]
      assert_equal true, applied["applied"]
      assert_equal "INVALIDATED", applied["resulting_record_status"]
      assert_equal record_ref, applied["old_record_ref"],
                   "舊的 ref 永遠要在——history_erasure 是 forbidden"

      # 作廢之後召回不再回它。
      _r8, pack = client.call_tool("personal_memory_recall", { "intent" => "WAL 備份" })
      refute_includes pack["selected_memories"].to_a.map { |m| m["memory_ref"] }, record_ref
    end
  end

  # apply_correction 的 schema 一樣不得有 decided_by。
  def test_apply_correction_does_not_expose_decided_by
    with_mcp do |client, _store, _dir, _home|
      tools = client.rpc("tools/list")
      tool = (tools&.dig("result", "tools") || [])
             .find { |t| t["name"] == "personal_memory_apply_correction" }
      refute_nil tool
      props = tool.dig("inputSchema", "properties") || {}
      refute props.key?("decided_by"), "decided_by 不得出現在 schema 裡"
    end
  end

  # accept 的 schema 不得有 decided_by——模型不能把一筆標成 AI 決定的。
  def test_accept_tool_does_not_expose_decided_by
    with_mcp do |client, _store, _dir, _home|
      tools = client.rpc("tools/list")
      accept = (tools&.dig("result", "tools") || []).find { |t| t["name"] == "personal_memory_accept" }
      refute_nil accept
      props = accept.dig("inputSchema", "properties") || {}
      refute props.key?("decided_by"), "decided_by 不得出現在 schema 裡"
    end
  end
end

# CLI 的 promote／recall 也要真的被執行過（同一條 Hard Stop 的要求）。
class CLISurfaceTest < Minitest::Test
  EXE = File.expand_path("../exe/omos-personal-memory", __dir__)

  def run_cli(*args, home:)
    # `exe/omos-personal-memory` 是 shell wrapper（會自己選 pinned ruby），
    # 所以**直接執行它**，不要用 RbConfig.ruby 去跑——那是使用者實際打的那條路。
    # 執行期紀錄：子命令是第一個引數。註解寫不出這一筆。
    Support.record_surface("cli_subcommand", args.first)
    out, err, st = Open3.capture3({ "HOME" => home,
                                    "BUNDLE_GEMFILE" => File.expand_path("../Gemfile", __dir__) },
                                  EXE, *args)
    [out, err, st]
  end

  def with_seeded
    Dir.mktmpdir do |dir|
      home = File.join(dir, "home")
      FileUtils.mkdir_p(home)
      store = File.join(dir, "personal.db")
      File.write(File.join(dir, "n.md"), "# 改用 WAL\n\n備份要帶走 -wal。\n")

      run_cli("init", "--store", store, home: home)
      run_cli("import", File.join(dir, "n.md"), "--store", store, "--memory-kind", "DECISION",
              "--owner", "urn:omos:employee:matt", "--tenant", "t-x", home: home)
      read, = run_cli("read", "--store", store, home: home)
      cand = read.lines.find { |l| l.start_with?("PersonalMemoryCandidate") }.split[1]
      yield store, home, cand, dir
    end
  end

  def test_cli_promote_runs_all_three_steps
    with_seeded do |store, home, cand, _dir|
      verify, _e, st = run_cli("promote", "verify", "--store", store, "--candidate", cand, home: home)
      assert st.success?, verify
      assert_includes verify, "查核 PASS"
      receipt = verify.lines.find { |l| l.start_with?("receipt ") }.split[1]

      ask, _e2, st2 = run_cli("promote", "ask", "--store", store, "--candidate", cand,
                              "--receipt", receipt, home: home)
      assert st2.success?, ask
      assert_includes ask, "要把這筆正式收進你的記憶嗎？"

      acc, _e3, st3 = run_cli("promote", "accept", "--store", store, "--candidate", cand,
                              "--receipt", receipt, "--answer", "好", home: home)
      assert st3.success?, acc
      assert_includes acc, "已升格成記憶"
    end
  end

  def test_cli_promote_decline_keeps_it_a_proposal
    with_seeded do |store, home, cand, _dir|
      verify, = run_cli("promote", "verify", "--store", store, "--candidate", cand, home: home)
      receipt = verify.lines.find { |l| l.start_with?("receipt ") }.split[1]
      out, _e, st = run_cli("promote", "decline", "--store", store, "--candidate", cand,
                            "--receipt", receipt, "--answer", "不要", home: home)
      assert st.success?, out
      assert_includes out, "保留為提案"
      refute_includes out, "已升格成記憶"
    end
  end

  def test_cli_recall_finds_the_relevant_memory_and_says_nothing_when_unrelated
    with_seeded do |store, home, _cand, _dir|
      hit, _e, st = run_cli("recall", "--store", store, "--intent", "WAL 備份",
                            "--owner", "urn:omos:employee:matt", "--tenant", "t-x", home: home)
      assert st.success?, hit
      assert_includes hit, "WAL"

      miss, _e2, st2 = run_cli("recall", "--store", store, "--intent", "quantum knitting",
                               "--owner", "urn:omos:employee:matt", "--tenant", "t-x", home: home)
      assert st2.success?, miss
      assert_includes miss, "沒有相關的記憶"
      assert_includes miss, "不相關", "零結果必須說明為什麼"
    end
  end

  def test_cli_correct_runs_all_four_steps_and_keeps_the_old_row
    with_seeded do |store, home, cand, dir|
      verify, = run_cli("promote", "verify", "--store", store, "--candidate", cand, home: home)
      receipt = verify.lines.find { |l| l.start_with?("receipt ") }.split[1]
      run_cli("promote", "accept", "--store", store, "--candidate", cand,
              "--receipt", receipt, "--answer", "好", home: home)
      read, = run_cli("read", "--store", store, home: home)
      record = read.lines.find { |l| l.start_with?("PersonalMemoryRecord") }.split[1]
      refute_nil record, "前置條件：要先有一筆記憶"

      evidence = JSON.parse(File.read(
        Dir.glob(File.join(File.dirname(store), "evidence", "*", "envelope.json")).first
      ))["evidence_ref"]

      propose, _e, st = run_cli("correct", "propose", "--store", store, "--record", record,
                                "--kind", "INVALIDATE", "--evidence", evidence, home: home)
      assert st.success?, propose
      proposal = propose.lines.find { |l| l.start_with?("提案 ") }.split[1]

      cv, _e2, st2 = run_cli("correct", "verify", "--store", store,
                             "--proposal", proposal, home: home)
      assert st2.success?, cv
      assert_includes cv, "查核 PASS"
      cref = cv.lines.find { |l| l.start_with?("receipt ") }.split[1]

      ask, _e3, st3 = run_cli("correct", "ask", "--store", store, "--proposal", proposal,
                              "--receipt", cref, home: home)
      assert st3.success?, ask
      assert_includes ask, "要作廢這筆記憶嗎？"

      apply, _e4, st4 = run_cli("correct", "apply", "--store", store, "--proposal", proposal,
                                "--receipt", cref, "--answer", "對，記錯了", home: home)
      assert st4.success?, apply
      assert_includes apply, "已生效：INVALIDATED"
      assert_includes apply, "舊的紀錄仍然保留"

      # 舊列仍在資料庫裡——從 SQLite 直接確認，不看 CLI 的輸出。
      db = SQLite3::Database.new(store, readonly: true)
      begin
        assert_equal 1, db.get_first_value(
          "SELECT COUNT(*) FROM memory_rows WHERE row_id = ?", [record]
        ), "更正不是刪除"
      ensure
        db.close
      end
    end
  end

  def test_cli_inbox_shows_the_effective_state
    with_seeded do |store, home, cand, _dir|
      verify, = run_cli("promote", "verify", "--store", store, "--candidate", cand, home: home)
      receipt = verify.lines.find { |l| l.start_with?("receipt ") }.split[1]
      run_cli("promote", "accept", "--store", store, "--candidate", cand,
              "--receipt", receipt, "--answer", "好", home: home)

      out, _e, st = run_cli("inbox", "list", "--store", store, home: home)
      assert st.success?, out
      assert_includes out, "PROMOTED"
      assert_includes out, "已查核並經你同意的記憶"
    end
  end
end
