# frozen_string_literal: true

# **升格有的 gate，更正必須逐條具備。**
#
# ## 為什麼有這一支（Hard Stop 的產物）
#
# 更正那張卡的 review 連三次找到同一個根因：
#
#   第 1 輪 P1-1  subject 綁定        —— 升格有、更正沒有
#   第 1 輪 P1-2  store 的唯一性      —— 沒被用上
#   第 2 輪 P1    原子落地＋精確重放  —— 升格有、更正沒有
#
# 三次都是「既有的保護沒有套到新路徑」，而且每次都是 reviewer 替我找出來的。
# 第三次之後不該再等第四個被找到，要**一次把清單定完**。
#
# 所以這支把兩條路徑的 gate 排成對照表，**每一格都是真的行為斷言**，
# 不是原始碼字串比對（那是 surface_coverage 第一版犯過的錯）。
#
# 新增第三條「需要使用者同意才生效」的路徑時，在這裡加一欄；
# 少一格就轉紅。

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "minitest/autorun"
require "tmpdir"
require "json"
require "sqlite3"
require "omos/runtime"
require "omos/inbox"

class GateParityTest < Minitest::Test
  S = "LOCAL_CLI"
  OWNER = "urn:omos:employee:matt"
  TENANT = "t-x"

  # --- 共用腳架 ---------------------------------------------------------

  def with_store
    Dir.mktmpdir do |dir|
      path = File.join(dir, "personal.db")
      yield OMOS::Runtime.open(path), path, dir
    end
  end

  def seed_candidate(rt, path, dir, name: "n.md", body: "# 改用 WAL\n\n備份。\n")
    src = File.join(dir, name)
    File.write(src, body)
    OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                      owner_ref: OWNER, tenant_id: TENANT, surface: S)
    rt.read_rows(surface: S).select { |r| r[:kind] == "PersonalMemoryCandidate" }
      .map { |r| r[:row_id] }.last
  end

  def promote(rt, cand)
    v = rt.verify_candidate!(candidate_ref: cand, surface: S)
    q = rt.acceptance_question(candidate_ref: cand,
                               verification_receipt_ref: v["receipt_id"], surface: S)
    rec = rt.accept_candidate!(
      candidate_ref: cand, verification_receipt_ref: v["receipt_id"],
      consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                 "question" => q["question"], "answer" => "好" }, surface: S
    )[:record]
    [rec, v, q]
  end

  def evidence_of(rt)
    rt.read_rows(surface: S).find { |r| r[:kind] == "MemorySupportLink" }[:resource]["evidence_ref"]
  end

  def count(path, kind)
    db = SQLite3::Database.new(path, readonly: true)
    db.get_first_value("SELECT COUNT(*) FROM memory_rows WHERE kind = ?", [kind]).to_i
  ensure
    db&.close
  end

  # --- Gate 1：查核憑證必須是為這個 subject 發的 ------------------------

  def test_gate_subject_binding_on_both_paths
    # 升格側
    with_store do |rt, path, dir|
      a = seed_candidate(rt, path, dir, name: "a.md", body: "# A\n\n備份 A。\n")
      b = seed_candidate(rt, path, dir, name: "b.md", body: "# B\n\n備份 B。\n")
      a_v = rt.verify_candidate!(candidate_ref: a, surface: S)
      assert_equal "PASS", a_v["verification_status"], "前置條件"

      err = assert_raises(OMOS::Runtime::Rejected, "升格：A 的 receipt 不得用於 B") do
        rt.acceptance_question(candidate_ref: b,
                               verification_receipt_ref: a_v["receipt_id"], surface: S)
      end
      assert_includes err.message, "PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT"
    end

    # 更正側
    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      record, = promote(rt, cand)
      ev = evidence_of(rt)
      p1 = rt.propose_correction!(target_record_ref: record["record_id"],
                                  correction_kind: "INVALIDATE",
                                  evidence_refs: [ev], surface: S)
      v1 = rt.verify_correction!(proposal_ref: p1["proposal_id"], surface: S)
      p2 = rt.propose_correction!(target_record_ref: record["record_id"],
                                  correction_kind: "AMEND",
                                  evidence_refs: [ev], surface: S)
      assert_equal "PASS", v1["verification_status"], "前置條件"

      err = assert_raises(OMOS::Runtime::Rejected, "更正：P1 的 receipt 不得用於 P2") do
        rt.correction_question(proposal_ref: p2["proposal_id"],
                               verification_receipt_ref: v1["receipt_id"], surface: S)
      end
      assert_includes err.message, "PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT"
    end
  end

  # --- Gate 2：查核沒 PASS 連問都不准問 ---------------------------------

  def test_gate_verification_must_pass_before_asking_on_both_paths
    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      FileUtils.rm_rf(OMOS::EvidenceSnapshot.root(path))
      v = rt.verify_candidate!(candidate_ref: cand, surface: S)
      assert_equal "FAIL", v["verification_status"], "前置條件：升格側要 FAIL"
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.acceptance_question(candidate_ref: cand,
                               verification_receipt_ref: v["receipt_id"], surface: S)
      end
      assert_includes err.message, "PMR_VERIFICATION_NOT_PASSED"
    end

    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      record, = promote(rt, cand)
      ghost = "urn:omos:evidence:0190ffff-0000-7000-8000-000000000099"
      pr = rt.propose_correction!(target_record_ref: record["record_id"],
                                  correction_kind: "INVALIDATE",
                                  evidence_refs: [ghost], surface: S)
      v = rt.verify_correction!(proposal_ref: pr["proposal_id"], surface: S)
      assert_equal "FAIL", v["verification_status"], "前置條件：更正側要 FAIL"
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.correction_question(proposal_ref: pr["proposal_id"],
                               verification_receipt_ref: v["receipt_id"], surface: S)
      end
      assert_includes err.message, "PMR_VERIFICATION_NOT_PASSED"
    end
  end

  # --- Gate 3：必須問過才能記答案 ---------------------------------------

  def test_gate_must_have_been_asked_on_both_paths
    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      v = rt.verify_candidate!(candidate_ref: cand, surface: S)
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.accept_candidate!(
          candidate_ref: cand, verification_receipt_ref: v["receipt_id"],
          consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                     "question" => "要收進記憶嗎？［#{cand}］", "answer" => "好" }, surface: S
        )
      end
      assert_includes err.message, OMOS::Runtime::ACCEPTANCE_WITHOUT_REQUEST
    end

    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      record, = promote(rt, cand)
      ev = evidence_of(rt)
      pr = rt.propose_correction!(target_record_ref: record["record_id"],
                                  correction_kind: "INVALIDATE",
                                  evidence_refs: [ev], surface: S)
      v = rt.verify_correction!(proposal_ref: pr["proposal_id"], surface: S)
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.apply_correction!(
          proposal_ref: pr["proposal_id"], verification_receipt_ref: v["receipt_id"],
          consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                     "question" => "要作廢嗎？［#{pr["proposal_id"]}］", "answer" => "好" },
          surface: S
        )
      end
      assert_includes err.message, OMOS::Runtime::ACCEPTANCE_WITHOUT_REQUEST
    end
  end

  # --- Gate 4：decided_by 必須是 USER -----------------------------------

  def test_gate_only_the_user_can_decide_on_both_paths
    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      v = rt.verify_candidate!(candidate_ref: cand, surface: S)
      q = rt.acceptance_question(candidate_ref: cand,
                                 verification_receipt_ref: v["receipt_id"], surface: S)
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.accept_candidate!(
          candidate_ref: cand, verification_receipt_ref: v["receipt_id"],
          consent: { "decision" => "ACCEPTED", "decided_by" => "AI",
                     "question" => q["question"], "answer" => "我覺得可以" }, surface: S
        )
      end
      assert_includes err.message, OMOS::Runtime::ACCEPTANCE_NOT_GIVEN
    end

    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      record, = promote(rt, cand)
      ev = evidence_of(rt)
      pr = rt.propose_correction!(target_record_ref: record["record_id"],
                                  correction_kind: "INVALIDATE",
                                  evidence_refs: [ev], surface: S)
      v = rt.verify_correction!(proposal_ref: pr["proposal_id"], surface: S)
      q = rt.correction_question(proposal_ref: pr["proposal_id"],
                                 verification_receipt_ref: v["receipt_id"], surface: S)
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.apply_correction!(
          proposal_ref: pr["proposal_id"], verification_receipt_ref: v["receipt_id"],
          consent: { "decision" => "ACCEPTED", "decided_by" => "AI",
                     "question" => q["question"], "answer" => "我覺得可以" }, surface: S
        )
      end
      assert_includes err.message, OMOS::Runtime::CORRECTION_NOT_ACCEPTED
    end
  end

  # --- Gate 5：generic write 不得偽造那張 receipt ------------------------

  def test_gate_generic_write_cannot_forge_the_receipt_on_both_paths
    with_store do |rt, _path, _dir|
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.write_row(kind: "AcceptanceReceipt", idempotency_key: "f1", surface: S,
                     resource: { "decided_by" => "USER" })
      end
      assert_includes err.message, OMOS::Runtime::ACCEPTANCE_CALLER_ISSUED

      err2 = assert_raises(OMOS::Runtime::Rejected) do
        rt.write_row(kind: "MemorySupersessionReceipt", idempotency_key: "f2", surface: S,
                     resource: { "correction_kind" => "AMEND" })
      end
      assert_includes err2.message, OMOS::Runtime::CORRECTION_CALLER_ISSUED
    end
  end

  # --- Gate 6：原子落地——失敗時不留半套 --------------------------------

  def test_gate_atomic_landing_on_both_paths
    # 升格側：注入交易中第二個 INSERT 失敗 → acceptance 與 Record 都不留。
    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      v = rt.verify_candidate!(candidate_ref: cand, surface: S)
      q = rt.acceptance_question(candidate_ref: cand,
                                 verification_receipt_ref: v["receipt_id"], surface: S)
      calls = 0
      rt.store.db.define_singleton_method(:execute) do |*args, **kwargs|
        if args[0].to_s.start_with?("INSERT INTO memory_rows")
          calls += 1
          raise SQLite3::SQLException, "注入" if calls == 2
        end
        super(*args, **kwargs)
      end
      assert_raises(SQLite3::SQLException) do
        rt.accept_candidate!(
          candidate_ref: cand, verification_receipt_ref: v["receipt_id"],
          consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                     "question" => q["question"], "answer" => "好" }, surface: S
        )
      end
      assert_equal 0, count(path, "AcceptanceReceipt"), "升格：不得留半套"
      assert_equal 0, count(path, "PersonalMemoryRecord")
    end

    # 更正側：SUPERSEDE 缺 new_record_ref → acceptance 也不得增加。
    #
    # reviewer 的 Q3 指出原本那條只驗 supersession=0、沒驗 acceptance，
    # 所以「留下已接受但沒生效」會通過。
    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      record, = promote(rt, cand)
      ev = evidence_of(rt)
      before = count(path, "AcceptanceReceipt")
      pr = rt.propose_correction!(target_record_ref: record["record_id"],
                                  correction_kind: "SUPERSEDE",
                                  evidence_refs: [ev], surface: S)
      v = rt.verify_correction!(proposal_ref: pr["proposal_id"], surface: S)
      q = rt.correction_question(proposal_ref: pr["proposal_id"],
                                 verification_receipt_ref: v["receipt_id"], surface: S)
      assert_raises(OMOS::Runtime::Rejected) do
        rt.apply_correction!(
          proposal_ref: pr["proposal_id"], verification_receipt_ref: v["receipt_id"],
          consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                     "question" => q["question"], "answer" => "換掉" },
          surface: S # 故意不給 new_record_ref
        )
      end
      assert_equal before, count(path, "AcceptanceReceipt"),
                   "更正：不得留下「已接受但沒生效」的 acceptance"
      assert_equal 0, count(path, "MemorySupersessionReceipt")
    end

    # **真的在兩列之間注入失敗。**
    #
    # 上面那段的失敗發生在 `receipt_problem`，也就是**還沒開始落地之前**，
    # 所以它證明不了「兩列同一交易」——我用變異測出來：把兩列拆成各自
    # commit，上面那段仍然全綠。
    #
    # 這一段讓**第二個 INSERT** 失敗（第一個是 acceptance），於是只有
    # 「同一交易」才會讓 acceptance 一起回滾。
    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      record, = promote(rt, cand)
      ev = evidence_of(rt)
      pr = rt.propose_correction!(target_record_ref: record["record_id"],
                                  correction_kind: "INVALIDATE",
                                  evidence_refs: [ev], surface: S)
      v = rt.verify_correction!(proposal_ref: pr["proposal_id"], surface: S)
      q = rt.correction_question(proposal_ref: pr["proposal_id"],
                                 verification_receipt_ref: v["receipt_id"], surface: S)
      before = count(path, "AcceptanceReceipt")
      sup_before = count(path, "MemorySupersessionReceipt")
      assert_equal 0, sup_before, "前置條件：還沒有 supersession"

      calls = 0
      rt.store.db.define_singleton_method(:execute) do |*args, **kwargs|
        if args[0].to_s.start_with?("INSERT INTO memory_rows")
          calls += 1
          raise SQLite3::SQLException, "注入：第二列失敗" if calls == 2
        end
        super(*args, **kwargs)
      end

      assert_raises(SQLite3::SQLException) do
        rt.apply_correction!(
          proposal_ref: pr["proposal_id"], verification_receipt_ref: v["receipt_id"],
          consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                     "question" => q["question"], "answer" => "作廢" }, surface: S
        )
      end

      # 前置條件：注入必須真的被觸發，否則這段沒測到東西。
      assert_operator calls, :>=, 2, "注入必須真的打到第二個 INSERT"
      assert_equal before, count(path, "AcceptanceReceipt"),
                   "兩列必須同一交易：第二列失敗時 acceptance 也要回滾"
      assert_equal 0, count(path, "MemorySupersessionReceipt")
    end
  end

  # --- Gate 7：完全相同的請求可以重放 -----------------------------------

  def test_gate_exact_replay_is_idempotent_on_both_paths
    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      v = rt.verify_candidate!(candidate_ref: cand, surface: S)
      q = rt.acceptance_question(candidate_ref: cand,
                                 verification_receipt_ref: v["receipt_id"], surface: S)
      args = { candidate_ref: cand, verification_receipt_ref: v["receipt_id"],
               consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                          "question" => q["question"], "answer" => "好" }, surface: S }
      first = rt.accept_candidate!(**args)
      second = rt.accept_candidate!(**args)
      assert_equal first[:record]["record_id"], second[:record]["record_id"]
      assert_equal 1, count(path, "PersonalMemoryRecord"), "升格：重放不得多一列"
    end

    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      record, = promote(rt, cand)
      ev = evidence_of(rt)
      pr = rt.propose_correction!(target_record_ref: record["record_id"],
                                  correction_kind: "INVALIDATE",
                                  evidence_refs: [ev], surface: S)
      v = rt.verify_correction!(proposal_ref: pr["proposal_id"], surface: S)
      q = rt.correction_question(proposal_ref: pr["proposal_id"],
                                 verification_receipt_ref: v["receipt_id"], surface: S)
      args = { proposal_ref: pr["proposal_id"], verification_receipt_ref: v["receipt_id"],
               consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                          "question" => q["question"], "answer" => "作廢" }, surface: S }
      first = rt.apply_correction!(**args)
      sleep 1.1   # 跨過秒邊界：同秒內測不出時間相依的重放判定
      second = rt.apply_correction!(**args)
      assert_equal first[:receipt]["receipt_id"], second[:receipt]["receipt_id"],
                   "更正：完全相同的成功請求必須可以重試"
      assert_equal 1, count(path, "MemorySupersessionReceipt")
    end
  end

  # --- Gate 8：拒絕留痕但不生效 -----------------------------------------

  def test_gate_declining_records_but_does_not_take_effect_on_both_paths
    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      v = rt.verify_candidate!(candidate_ref: cand, surface: S)
      q = rt.acceptance_question(candidate_ref: cand,
                                 verification_receipt_ref: v["receipt_id"], surface: S)
      out = rt.accept_candidate!(
        candidate_ref: cand, verification_receipt_ref: v["receipt_id"],
        consent: { "decision" => "DECLINED", "decided_by" => "USER",
                   "question" => q["question"], "answer" => "不要" }, surface: S
      )
      assert_nil out[:record]
      assert_equal 0, count(path, "PersonalMemoryRecord")
      assert_equal 1, count(path, "AcceptanceReceipt"), "升格：拒絕要留痕"
    end

    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      record, = promote(rt, cand)
      ev = evidence_of(rt)
      before = count(path, "AcceptanceReceipt")
      pr = rt.propose_correction!(target_record_ref: record["record_id"],
                                  correction_kind: "INVALIDATE",
                                  evidence_refs: [ev], surface: S)
      v = rt.verify_correction!(proposal_ref: pr["proposal_id"], surface: S)
      q = rt.correction_question(proposal_ref: pr["proposal_id"],
                                 verification_receipt_ref: v["receipt_id"], surface: S)
      out = rt.apply_correction!(
        proposal_ref: pr["proposal_id"], verification_receipt_ref: v["receipt_id"],
        consent: { "decision" => "DECLINED", "decided_by" => "USER",
                   "question" => q["question"], "answer" => "不用改" }, surface: S
      )
      assert_nil out[:receipt]
      assert_equal 0, count(path, "MemorySupersessionReceipt")
      assert_equal before + 1, count(path, "AcceptanceReceipt"), "更正：拒絕要留痕"
    end
  end

  # --- Gate 9：完整解析與 identity 綁定 --------------------------------
  #
  # review 第 3 輪的 P1，也是**第四次**「升格有、更正沒有」。
  #
  # 產品不得信任持久化的列：那一列可能是舊版本或直接存取寫進去的。
  # 所以兩條路徑都必須**完整解析** receipt（checks 與 status 的一致性、
  # subject、tenant／owner、基本形狀），不是只比 subject 與字面 PASS。
  def test_gate_full_receipt_parsing_on_both_paths
    # 偽造一張持久化的 receipt：subject 對、status=PASS、checks 卻是 FAIL、
    # identity 錯、issued_by 自報。**繞過產品直接寫進 store**。
    forge = lambda do |path, subject_ref|
      receipt = { "receipt_id" => "urn:omos:personal-memory:verification-receipt:" \
                                  "0190ffff-0000-7000-8000-0000000000aa",
                  "tenant_id" => "t-WRONG",
                  "employee_owner_ref" => "urn:omos:employee:someone-else",
                  "subject_candidate_ref" => subject_ref,
                  "verification_status" => "PASS",
                  "checks" => [{ "check_id" => "X", "outcome" => "FAIL",
                                 "detail" => "d", "resolved_ref" => "r" }],
                  "issued_by" => "CALLER_FORGED",
                  "issued_at" => "2026-01-01T00:00:00Z" }
      db = SQLite3::Database.new(path)
      begin
        db.execute(
          "INSERT INTO memory_rows (row_id,kind,idempotency_key,supersedes_ref," \
          "canonical,resource_json,created_at) VALUES (?,?,?,?,?,?,?)",
          [receipt["receipt_id"], "VerificationReceipt", "forged-#{subject_ref[-8..]}", nil,
           JSON.generate(receipt), JSON.generate(receipt), "2026-01-01T00:00:00Z"]
        )
      ensure
        db.close
      end
      # 前置條件：parser 自己必須認為它有問題，否則這條測不到「有沒有解析」。
      refute_nil OMOS::Verification.receipt_problem(receipt),
                 "前置條件：這張偽造 receipt 必須被 parser 判出問題"
      receipt
    end

    # 升格側
    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      receipt = forge.call(path, cand)
      fresh = OMOS::Runtime.open(path)
      begin
        err = assert_raises(OMOS::Runtime::Rejected, "升格：偽造的持久化 receipt 必須被拒") do
          fresh.acceptance_question(candidate_ref: cand,
                                    verification_receipt_ref: receipt["receipt_id"], surface: S)
        end
        assert_includes err.message, "PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT"
      ensure
        fresh.store.close
      end
    end

    # 更正側——三種副作用都必須是 0。
    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      record, = promote(rt, cand)
      ev = evidence_of(rt)
      pr = rt.propose_correction!(target_record_ref: record["record_id"],
                                  correction_kind: "INVALIDATE",
                                  evidence_refs: [ev], surface: S)
      receipt = forge.call(path, pr["proposal_id"])

      fresh = OMOS::Runtime.open(path)
      begin
        acc_before = count(path, "AcceptanceReceipt")
        req_before = fresh.operation_log.fetch("operations")
                          .count { |o| o["kind"] == OMOS::Runtime::ACCEPTANCE_REQUESTED }

        err = assert_raises(OMOS::Runtime::Rejected) do
          fresh.correction_question(proposal_ref: pr["proposal_id"],
                                    verification_receipt_ref: receipt["receipt_id"], surface: S)
        end
        assert_includes err.message, "PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT"

        # 拒絕後三種副作用皆為 0（reviewer 明列的要求）。
        req_after = fresh.operation_log.fetch("operations")
                         .count { |o| o["kind"] == OMOS::Runtime::ACCEPTANCE_REQUESTED }
        assert_equal req_before, req_after, "不得增加 ACCEPTANCE_REQUESTED"
        assert_equal acc_before, count(path, "AcceptanceReceipt"), "不得增加 AcceptanceReceipt"
        assert_equal 0, count(path, "MemorySupersessionReceipt"),
                     "不得增加 MemorySupersessionReceipt"

        # apply 直接走也要被擋（不能只有 question 擋）。
        err2 = assert_raises(OMOS::Runtime::Rejected) do
          fresh.apply_correction!(
            proposal_ref: pr["proposal_id"], verification_receipt_ref: receipt["receipt_id"],
            consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                       "question" => "要作廢嗎？［#{pr["proposal_id"]}］", "answer" => "好" },
            surface: S
          )
        end
        assert_includes err2.message, "PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT"
        assert_equal 0, count(path, "MemorySupersessionReceipt")
      ensure
        fresh.store.close
      end
    end
  end

  # Gate 10：tenant／owner 錯但 checks 一致的情形也要擋。
  #
  # review 第 4 輪 P2：我第一版只直接呼叫 parser，所以把
  # `correction_verification!` 傳給 parser 的 tenant／owner 改成**從 receipt
  # 自己取**（identity gate 實質失效）之後，整套 gate_parity 仍然 12/79 全綠。
  # 交付包說「Gate 10 已鎖住整合」比實際覆蓋強。
  #
  # 現在走產品路徑：把一張**只有 identity 錯**的 receipt 寫進 store，
  # 再分別呼叫 `correction_question` 與 `apply_correction!`。
  def test_gate_identity_binding_is_enforced_on_the_correction_product_path
    with_store do |rt, path, dir|
      cand = seed_candidate(rt, path, dir)
      record, = promote(rt, cand)
      ev = evidence_of(rt)
      pr = rt.propose_correction!(target_record_ref: record["record_id"],
                                  correction_kind: "INVALIDATE",
                                  evidence_refs: [ev], surface: S)
      real = rt.verify_correction!(proposal_ref: pr["proposal_id"], surface: S)
      assert_equal "PASS", real["verification_status"], "前置條件：真的那張要 PASS"

      # **只動 identity**：checks 與 status 仍然一致、subject 仍然對。
      bad = real.merge(
        "receipt_id" => "urn:omos:personal-memory:verification-receipt:" \
                        "0190ffff-0000-7000-8000-0000000000bb",
        "tenant_id" => "t-WRONG",
        "employee_owner_ref" => "urn:omos:employee:someone-else"
      )
      # 前置條件：它與「真的那張」只差 identity，否則這條測到的是別的東西。
      assert_equal real["checks"], bad["checks"]
      assert_equal real["verification_status"], bad["verification_status"]
      assert_equal real["subject_candidate_ref"], bad["subject_candidate_ref"]

      db = SQLite3::Database.new(path)
      begin
        db.execute(
          "INSERT INTO memory_rows (row_id,kind,idempotency_key,supersedes_ref," \
          "canonical,resource_json,created_at) VALUES (?,?,?,?,?,?,?)",
          [bad["receipt_id"], "VerificationReceipt", "identity-only", nil,
           JSON.generate(bad), JSON.generate(bad), "2026-01-01T00:00:00Z"]
        )
      ensure
        db.close
      end

      fresh = OMOS::Runtime.open(path)
      begin
        acc_before = count(path, "AcceptanceReceipt")
        req_before = fresh.operation_log.fetch("operations")
                          .count { |o| o["kind"] == OMOS::Runtime::ACCEPTANCE_REQUESTED }

        err = assert_raises(OMOS::Runtime::Rejected, "question 必須擋 identity 不符") do
          fresh.correction_question(proposal_ref: pr["proposal_id"],
                                    verification_receipt_ref: bad["receipt_id"], surface: S)
        end
        assert_includes err.message, "PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT"

        err2 = assert_raises(OMOS::Runtime::Rejected, "apply 也必須擋") do
          fresh.apply_correction!(
            proposal_ref: pr["proposal_id"], verification_receipt_ref: bad["receipt_id"],
            consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                       "question" => "要作廢嗎？［#{pr["proposal_id"]}］", "answer" => "好" },
            surface: S
          )
        end
        assert_includes err2.message, "PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT"

        # 三種副作用都維持 0。
        req_after = fresh.operation_log.fetch("operations")
                         .count { |o| o["kind"] == OMOS::Runtime::ACCEPTANCE_REQUESTED }
        assert_equal req_before, req_after, "不得增加 ACCEPTANCE_REQUESTED"
        assert_equal acc_before, count(path, "AcceptanceReceipt"), "不得增加 AcceptanceReceipt"
        assert_equal 0, count(path, "MemorySupersessionReceipt"),
                     "不得增加 MemorySupersessionReceipt"
      ensure
        fresh.store.close
      end
    end
  end

  # ## 這張清單**不能**宣稱 gate inventory 完整
  #
  # reviewer 第 3 輪一句話點破：
  #
  # > 八條清單的固定數量只能證明八條沒少，不能證明 gate inventory 完整
  #
  # 他是對的，而且那正是為什麼我補了三次還漏掉第四條。所以：
  #
  #   ① 這個數字只保證**已知的這幾條沒少**，不保證沒有第十條
  #   ② 真正讓 parity 結構成立的不是清單，是**兩條路徑共用同一份實作**
  #      ——下面那條斷言盯的就是這件事
  def test_the_gate_list_is_explicit
    gates = methods.grep(/^test_gate_/)
    assert_equal 10, gates.size,
                 "gate 對照表目前 10 條。**這個數字不證明清單完整**，" \
                 "只證明已知的這幾條沒被刪掉"
  end

  # **真正的 parity 來自共用實作，不是清單。**
  #
  # 四次「升格有、更正沒有」的共同原因是我寫了平行判定。所以這條盯著
  # 「更正那側有沒有呼叫共用的 parser」——它是 tripwire，不是證明：
  # 它擋得住「有人又去寫第二份判定」，擋不住「共用的那份本身不夠」。
  # 後者只能靠上面那些行為斷言。
  def test_the_correction_path_reuses_the_shared_receipt_parser
    # 用反射找方法**現在**定義在哪個檔案，不寫死 runtime.rb——重構把更正搬到
    # runtime/correction_slice.rb 時，寫死路徑與縮排讓這條在搬動當下直接斷掉。
    # 結束的 `end` 用定義行自己的縮排去配，才不會被內層的 `end` 提早截斷。
    file, = OMOS::Runtime.instance_method(:correction_verification!).source_location
    src = File.read(file)
    body = src[/^( *)private def correction_verification!.*?\n\1end\n/m]
    refute_nil body, "找不到 correction_verification!——枚舉本身壞了"
    assert_includes body, "Verification.receipt_problem",
                    "更正那側必須呼叫共用的 parser，不得自己寫第二份判定"
  end
end
