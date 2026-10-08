# frozen_string_literal: true

# 改掉記錯的（SSP-293 correction_flow）。
#
# ## 這支的紀律（召回卡五輪的教訓）
#
# 每一條都：
#   ① 正面斷言從 **SQLite 直接讀**，不看 API 的回傳值
#   ② 帶**前置條件斷言**（「這個案例必須真的 X」），否則案例會在不該綠時綠
#   ③ 反面斷言要能分辨「被擋住」與「根本沒走到那條路」

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "minitest/autorun"
require "tmpdir"
require "json"
require "sqlite3"
require "omos/runtime"
require "omos/inbox"

class CorrectionTest < Minitest::Test
  S = "LOCAL_CLI"
  OWNER = "urn:omos:employee:matt"
  TENANT = "t-x"

  def with_memory
    Dir.mktmpdir do |dir|
      path = File.join(dir, "personal.db")
      rt = OMOS::Runtime.open(path)
      src = File.join(dir, "n.md")
      File.write(src, "# 改用 WAL\n\n備份只要帶走 .db 就好。\n")
      OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                        owner_ref: OWNER, tenant_id: TENANT, surface: S)
      cand = rt.read_rows(surface: S).find { |r| r[:kind] == "PersonalMemoryCandidate" }[:row_id]
      receipt = rt.verify_candidate!(candidate_ref: cand, surface: S)
      asked = rt.acceptance_question(candidate_ref: cand,
                                     verification_receipt_ref: receipt["receipt_id"], surface: S)
      record = rt.accept_candidate!(
        candidate_ref: cand, verification_receipt_ref: receipt["receipt_id"],
        consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                   "question" => asked["question"], "answer" => "好" }, surface: S
      )[:record]
      evidence = rt.read_rows(surface: S)
                   .find { |r| r[:kind] == "MemorySupportLink" }[:resource]["evidence_ref"]
      yield rt, path, record, evidence, dir
    end
  end

  def raw(path, kind)
    db = SQLite3::Database.new(path, readonly: true)
    db.execute("SELECT resource_json FROM memory_rows WHERE kind = ?", [kind])
      .map { |r| JSON.parse(r[0]) }
  ensure
    db&.close
  end

  def raw_row(path, row_id)
    db = SQLite3::Database.new(path, readonly: true)
    json = db.get_first_value("SELECT resource_json FROM memory_rows WHERE row_id = ?", [row_id])
    json && JSON.parse(json)
  ensure
    db&.close
  end

  def correct!(rt, record_ref, evidence, kind: "INVALIDATE", answer: "對，記錯了",
               decision: "ACCEPTED", new_record_ref: nil)
    proposal = rt.propose_correction!(target_record_ref: record_ref, correction_kind: kind,
                                      evidence_refs: [evidence], surface: S)
    verification = rt.verify_correction!(proposal_ref: proposal["proposal_id"], surface: S)
    asked = rt.correction_question(proposal_ref: proposal["proposal_id"],
                                   verification_receipt_ref: verification["receipt_id"],
                                   surface: S)
    out = rt.apply_correction!(
      proposal_ref: proposal["proposal_id"],
      verification_receipt_ref: verification["receipt_id"],
      consent: { "decision" => decision, "decided_by" => "USER",
                 "question" => asked["question"], "answer" => answer },
      new_record_ref: new_record_ref, surface: S
    )
    [proposal, verification, out]
  end

  # --- A1：作廢之後召回不再回傳，但列仍在資料庫裡 -----------------------

  def test_invalidating_stops_recall_but_keeps_the_row
    with_memory do |rt, path, record, evidence|
      # 前置條件：更正之前召回得到它。
      before = rt.recall(request: recall_request, surface: S)
      assert_equal 1, before["selected_memories"].size, "前置條件：更正前召回得到那一筆"

      correct!(rt, record["record_id"], evidence, kind: "INVALIDATE")

      after = rt.recall(request: recall_request, surface: S)
      refute_includes after["selected_memories"].map { |m| m["memory_ref"] },
                      record["record_id"], "作廢之後不得再召回"

      # **但它還在**——history_erasure 是 forbidden。從 SQLite 直接確認。
      row = raw_row(path, record["record_id"])
      refute_nil row, "更正不是刪除：那一列必須還在"
      assert_equal "ACTIVE", row["record_status"],
                   "列上的狀態是建立當時的事實，不得被改寫"
    end
  end

  def test_the_receipt_always_keeps_the_old_record_ref
    with_memory do |rt, path, record, evidence|
      correct!(rt, record["record_id"], evidence, kind: "INVALIDATE")

      receipts = raw(path, "MemorySupersessionReceipt")
      assert_equal 1, receipts.size
      assert_equal record["record_id"], receipts.first["old_record_ref"],
                   "old_record_ref 是 history_erasure 的反證，必須永遠在"
      assert_equal "INVALIDATED", receipts.first["resulting_record_status"]
    end
  end

  def test_the_effective_state_comes_from_the_receipt_not_the_row
    with_memory do |rt, path, record, evidence|
      correct!(rt, record["record_id"], evidence, kind: "INVALIDATE")

      idx = OMOS::EffectiveState.index(rt.read_rows(surface: S))
      state = OMOS::EffectiveState.for_record(record["record_id"], idx)
      assert_equal OMOS::EffectiveState::RECORD_INVALIDATED, state["state"]
      assert_equal false, state["effective"]
      assert_includes state["standing"], "仍留著"

      # 列上的值沒變——兩者刻意不同步，這就是「不改列」的證據。
      assert_equal "ACTIVE", raw_row(path, record["record_id"])["record_status"]
    end
  end

  # --- A2：取代之後召回回傳新的，舊的指向新的 ---------------------------

  def test_superseding_points_the_old_record_at_the_new_one
    with_memory do |rt, path, record, evidence, dir|
      # 先造出接替的那一筆。
      src = File.join(dir, "new.md")
      File.write(src, "# 改用 WAL（更正）\n\n備份要帶走 .db 與 -wal、-shm 三個檔。\n")
      OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                        owner_ref: OWNER, tenant_id: TENANT, surface: S)
      new_cand = rt.read_rows(surface: S)
                   .select { |r| r[:kind] == "PersonalMemoryCandidate" }
                   .find { |r| r[:resource].dig("content", "statement_or_structured_content")
                                           .include?("更正") }[:row_id]
      v = rt.verify_candidate!(candidate_ref: new_cand, surface: S)
      a = rt.acceptance_question(candidate_ref: new_cand,
                                 verification_receipt_ref: v["receipt_id"], surface: S)
      new_record = rt.accept_candidate!(
        candidate_ref: new_cand, verification_receipt_ref: v["receipt_id"],
        consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                   "question" => a["question"], "answer" => "好" }, surface: S
      )[:record]

      correct!(rt, record["record_id"], evidence, kind: "SUPERSEDE",
               new_record_ref: new_record["record_id"])

      receipt = raw(path, "MemorySupersessionReceipt").first
      assert_equal "SUPERSEDED", receipt["resulting_record_status"]
      assert_equal new_record["record_id"], receipt["new_record_ref"]
      refute_equal receipt["new_record_ref"], receipt["old_record_ref"]

      idx = OMOS::EffectiveState.index(rt.read_rows(surface: S))
      old_state = OMOS::EffectiveState.for_record(record["record_id"], idx)
      assert_equal OMOS::EffectiveState::RECORD_SUPERSEDED, old_state["state"]
      assert_equal new_record["record_id"], old_state["replaced_by"],
                   "舊的必須指向接替它的那一筆"

      # 新的那一筆仍然有效、仍然召得回來。
      new_state = OMOS::EffectiveState.for_record(new_record["record_id"], idx)
      assert_equal true, new_state["effective"]
      refute_nil raw_row(path, record["record_id"]), "舊的那一列仍在"
    end
  end

  def test_supersede_without_a_new_record_ref_is_refused
    with_memory do |rt, path, record, evidence|
      before = raw(path, "AcceptanceReceipt").size
      err = assert_raises(OMOS::Runtime::Rejected) do
        correct!(rt, record["record_id"], evidence, kind: "SUPERSEDE", new_record_ref: nil)
      end
      assert_match(/new_record_ref/, err.message)
      assert_empty raw(path, "MemorySupersessionReceipt")
      # review 第 3 輪 Q3：原本只驗 supersession=0，沒驗 acceptance——
      # 於是「留下已接受但沒生效」會通過。
      assert_equal before, raw(path, "AcceptanceReceipt").size,
                   "失敗的 apply 不得留下 acceptance"
    end
  end

  # **兩層各自承重。**
  #
  # 上面那條只證明「被擋住了」。發行端的自檢（`receipt_problem`）與契約層的
  # evaluator 都會擋，而兩邊的錯誤訊息都含 `new_record_ref`，所以上面那條
  # 分不出是哪一層——變異測試顯示拿掉發行端那一條檢查，它仍然綠。
  #
  # 所以直接測發行端那一層。少了這條，發行端的自檢就是個沒人驗的裝飾。
  def test_the_issuer_side_self_check_also_rejects_a_supersede_without_a_new_record
    receipt = { "receipt_id" => "urn:omos:personal-memory:supersession-receipt:" \
                                "0190ffff-0000-7000-8000-000000000003",
                "tenant_id" => TENANT, "employee_owner_ref" => OWNER,
                "origin_proposal_ref" => "urn:omos:personal-memory:correction-proposal:" \
                                         "0190ffff-0000-7000-8000-000000000004",
                "target_record_ref" => "urn:omos:personal-memory:record:" \
                                       "0190ffff-0000-7000-8000-000000000005",
                "old_record_ref" => "urn:omos:personal-memory:record:" \
                                    "0190ffff-0000-7000-8000-000000000005",
                "correction_kind" => "SUPERSEDE",
                "resulting_record_status" => "SUPERSEDED",
                "verification_status" => "PASS",
                "verification_receipt_ref" => "urn:omos:personal-memory:verification-receipt:" \
                                              "0190ffff-0000-7000-8000-000000000006",
                "personal_acceptance_ref" => "urn:omos:personal-memory:acceptance-receipt:" \
                                             "0190ffff-0000-7000-8000-000000000007",
                "chronology" => { "created_at" => "2026-10-06T00:00:00Z" } }

      # 前置條件：補上 new_record_ref 之後這張 receipt 必須是合格的，
      # 否則下面的失敗可能來自別的欄位，這條就測不到它宣稱的事。
      ok = receipt.merge("new_record_ref" => "urn:omos:personal-memory:record:" \
                                             "0190ffff-0000-7000-8000-000000000008")
      assert_nil OMOS::Correction.receipt_problem(ok),
                 "前置條件：只差 new_record_ref 時其餘欄位都要合格"

      problem = OMOS::Correction.receipt_problem(receipt)
      refute_nil problem, "發行端的自檢必須擋住沒有 new_record_ref 的 SUPERSEDE"
      assert_match(/new_record_ref/, problem)
  end

  # --- A4／A5／A6：不得跳過查核或確認 -----------------------------------

  def test_the_question_is_refused_when_the_correction_verification_failed
    with_memory do |rt, _path, record, _evidence, dir|
      # 用一條解析不到的證據 → 查核必然 FAIL。
      ghost = "urn:omos:evidence:0190ffff-0000-7000-8000-000000000099"
      proposal = rt.propose_correction!(target_record_ref: record["record_id"],
                                        correction_kind: "INVALIDATE",
                                        evidence_refs: [ghost], surface: S)
      verification = rt.verify_correction!(proposal_ref: proposal["proposal_id"], surface: S)

      # 前置條件：這個案例必須真的查核失敗（否則它測不到 gate）。
      assert_equal "FAIL", verification["verification_status"]
      failed = verification["checks"].select { |c| c["outcome"] == "FAIL" }.map { |c| c["check_id"] }
      assert_includes failed, OMOS::Verification::CHECK_CORRECTION_EVIDENCE_RESOLVES

      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.correction_question(proposal_ref: proposal["proposal_id"],
                               verification_receipt_ref: verification["receipt_id"], surface: S)
      end
      assert_includes err.message, "PMR_VERIFICATION_NOT_PASSED"
    end
  end

  def test_applying_without_having_been_asked_is_refused
    with_memory do |rt, path, record, evidence|
      proposal = rt.propose_correction!(target_record_ref: record["record_id"],
                                        correction_kind: "INVALIDATE",
                                        evidence_refs: [evidence], surface: S)
      verification = rt.verify_correction!(proposal_ref: proposal["proposal_id"], surface: S)
      assert_equal "PASS", verification["verification_status"], "前置條件：查核要過"

      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.apply_correction!(
          proposal_ref: proposal["proposal_id"],
          verification_receipt_ref: verification["receipt_id"],
          # 自己組一句含 proposal ref 的問話，跳過 correction_question。
          consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                     "question" => "要作廢嗎？［#{proposal["proposal_id"]}］",
                     "answer" => "好" },
          surface: S
        )
      end
      assert_includes err.message, OMOS::Runtime::ACCEPTANCE_WITHOUT_REQUEST
      assert_empty raw(path, "MemorySupersessionReceipt")
    end
  end

  def test_ai_cannot_accept_a_correction_on_the_users_behalf
    with_memory do |rt, path, record, evidence|
      proposal = rt.propose_correction!(target_record_ref: record["record_id"],
                                        correction_kind: "INVALIDATE",
                                        evidence_refs: [evidence], surface: S)
      verification = rt.verify_correction!(proposal_ref: proposal["proposal_id"], surface: S)
      asked = rt.correction_question(proposal_ref: proposal["proposal_id"],
                                     verification_receipt_ref: verification["receipt_id"],
                                     surface: S)
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.apply_correction!(
          proposal_ref: proposal["proposal_id"],
          verification_receipt_ref: verification["receipt_id"],
          consent: { "decision" => "ACCEPTED", "decided_by" => "AI",
                     "question" => asked["question"], "answer" => "我覺得可以" },
          surface: S
        )
      end
      assert_includes err.message, OMOS::Runtime::CORRECTION_NOT_ACCEPTED
      assert_empty raw(path, "MemorySupersessionReceipt")
    end
  end

  def test_declining_a_correction_leaves_the_memory_untouched
    with_memory do |rt, path, record, evidence|
      _p, _v, out = correct!(rt, record["record_id"], evidence,
                             decision: "DECLINED", answer: "不用改")
      assert_nil out[:receipt], "拒絕不得生效"
      assert_empty raw(path, "MemorySupersessionReceipt")

      # 那筆記憶仍然有效、仍然召得回來。
      idx = OMOS::EffectiveState.index(rt.read_rows(surface: S))
      assert_equal true, OMOS::EffectiveState.for_record(record["record_id"], idx)["effective"]
      assert_equal 1, rt.recall(request: recall_request, surface: S)["selected_memories"].size

      # 但「問過、被拒」是事實，要留痕。
      declined = raw(path, "AcceptanceReceipt").select { |r| r["decision"] == "DECLINED" }
      assert_equal 1, declined.size
      assert_equal "不用改", declined.first["answer"]
    end
  end

  # --- A10／A11：偽造與空證據 -------------------------------------------

  def test_generic_write_cannot_forge_a_supersession_receipt
    with_memory do |rt, path, record, _evidence|
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.write_row(kind: "MemorySupersessionReceipt", idempotency_key: "forge", surface: S,
                     resource: { "receipt_id" => "urn:omos:personal-memory:" \
                                                 "supersession-receipt:" \
                                                 "0190ffff-0000-7000-8000-000000000001",
                                 "target_record_ref" => record["record_id"],
                                 "old_record_ref" => record["record_id"],
                                 "correction_kind" => "AMEND",
                                 "resulting_record_status" => "INVALIDATED" })
      end
      assert_includes err.message, OMOS::Runtime::CORRECTION_CALLER_ISSUED
      assert_empty raw(path, "MemorySupersessionReceipt")
    end
  end

  def test_a_correction_without_evidence_is_refused
    with_memory do |rt, path, record, _evidence|
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.propose_correction!(target_record_ref: record["record_id"],
                               correction_kind: "INVALIDATE",
                               evidence_refs: [], surface: S)
      end
      assert_includes err.message, OMOS::Runtime::CORRECTION_PROPOSAL_INVALID
      assert_empty raw(path, "MemoryCorrectionProposal")
    end
  end

  def test_correcting_someone_elses_memory_is_refused
    with_memory do |rt, path, record, evidence, dir|
      # 另一個人的記憶：直接用別人的身分匯入並升格會太長，
      # 所以改驗提案層的判準——target 的 owner 與提案不符時必須拒。
      proposal = { "proposal_id" => "urn:omos:personal-memory:correction-proposal:" \
                                    "0190ffff-0000-7000-8000-000000000002",
                   "tenant_id" => TENANT,
                   "employee_owner_ref" => "urn:omos:employee:someone-else",
                   "target_record_ref" => record["record_id"],
                   "correction_kind" => "INVALIDATE",
                   "correction_evidence_refs" => [evidence],
                   "proposed_by" => "urn:omos:employee:someone-else",
                   "chronology" => { "created_at" => "2026-10-06T00:00:00Z" } }
      problem = OMOS::Correction.proposal_problem(proposal, rows: rt.read_rows(surface: S))
      refute_nil problem
      assert_match(/不得更正別人的記憶/, problem)
    end
  end

  def test_the_resulting_status_cannot_be_supplied_by_a_caller
    with_memory do |rt, path, record, evidence|
      _p, _v, out = correct!(rt, record["record_id"], evidence, kind: "AMEND")
      receipt = out[:receipt]
      # AMEND 依契約映射到 SUPERSEDED，不是 INVALIDATED。
      assert_equal "SUPERSEDED", receipt["resulting_record_status"]

      forged = receipt.merge("resulting_record_status" => "INVALIDATED")
      problem = OMOS::Correction.receipt_problem(forged)
      refute_nil problem, "宣稱的狀態與 correction_kind 的映射不符時必須被拒"
      assert_match(/不一致/, problem)
    end
  end

  # --- repair-01：review 第 1 輪的兩條 P1 -------------------------------

  # P1-1：A 的 PASS receipt 不得套用到 B。
  #
  # 升格那條路早就有 subject 比對（`verification_row!`），**我做了卻沒套到
  # 更正**。原本的 A4 測試只測「自己的 FAIL receipt」，所以漏掉跨提案重放。
  def test_a_pass_receipt_from_another_proposal_cannot_be_borrowed
    with_memory do |rt, path, record, evidence|
      good = rt.propose_correction!(target_record_ref: record["record_id"],
                                    correction_kind: "INVALIDATE",
                                    evidence_refs: [evidence], surface: S)
      good_v = rt.verify_correction!(proposal_ref: good["proposal_id"], surface: S)

      ghost = "urn:omos:evidence:0190ffff-0000-7000-8000-000000000099"
      bad = rt.propose_correction!(target_record_ref: record["record_id"],
                                   correction_kind: "AMEND",
                                   evidence_refs: [ghost], surface: S)
      bad_v = rt.verify_correction!(proposal_ref: bad["proposal_id"], surface: S)

      # 前置條件：這個案例必須真的是「B 自己 FAIL、A 自己 PASS」，
      # 否則它測不到「借用」這件事。
      assert_equal "PASS", good_v["verification_status"], "前置條件：A 要 PASS"
      assert_equal "FAIL", bad_v["verification_status"], "前置條件：B 要 FAIL"

      before = journalled_requests(rt)
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.correction_question(proposal_ref: bad["proposal_id"],
                               verification_receipt_ref: good_v["receipt_id"], surface: S)
      end
      assert_includes err.message, "PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT"

      # **被拒時不得留下 ACCEPTANCE_REQUESTED** ——留了的話之後的 apply
      # 會找到一筆不該存在的紀錄。
      assert_equal before, journalled_requests(rt),
                   "被拒的 question 不得留下 ACCEPTANCE_REQUESTED"
      assert_empty raw(path, "MemorySupersessionReceipt")
    end
  end

  # apply 也要擋——question 與 apply 之間可能被換掉 receipt。
  def test_apply_also_refuses_a_borrowed_receipt
    with_memory do |rt, path, record, evidence|
      good = rt.propose_correction!(target_record_ref: record["record_id"],
                                    correction_kind: "INVALIDATE",
                                    evidence_refs: [evidence], surface: S)
      good_v = rt.verify_correction!(proposal_ref: good["proposal_id"], surface: S)
      asked = rt.correction_question(proposal_ref: good["proposal_id"],
                                     verification_receipt_ref: good_v["receipt_id"], surface: S)

      other = rt.propose_correction!(target_record_ref: record["record_id"],
                                     correction_kind: "AMEND",
                                     evidence_refs: [evidence], surface: S)
      other_v = rt.verify_correction!(proposal_ref: other["proposal_id"], surface: S)
      assert_equal "PASS", other_v["verification_status"], "前置條件：另一張也要 PASS"

      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.apply_correction!(
          proposal_ref: good["proposal_id"],
          # 換成另一份提案的 receipt——雖然它也 PASS。
          verification_receipt_ref: other_v["receipt_id"],
          consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                     "question" => asked["question"], "answer" => "好" },
          surface: S
        )
      end
      assert_includes err.message, "PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT"
      assert_empty raw(path, "MemorySupersessionReceipt")
    end
  end

  # P1-2：已失效的記憶不得再被更正。
  def test_an_invalidated_memory_cannot_be_corrected_again
    with_memory do |rt, path, record, evidence|
      correct!(rt, record["record_id"], evidence, kind: "INVALIDATE")
      assert_equal 1, raw(path, "MemorySupersessionReceipt").size, "前置條件：第一次要成功"

      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.propose_correction!(target_record_ref: record["record_id"],
                               correction_kind: "AMEND",
                               evidence_refs: [evidence], surface: S)
      end
      assert_includes err.message, OMOS::Runtime::CORRECTION_TARGET_NOT_EFFECTIVE
      assert_equal 1, raw(path, "MemorySupersessionReceipt").size,
                   "不得產生第二張 receipt"
    end
  end

  # 並行競爭：兩份提案都在還有效時問過，第一份生效後第二份必須被擋。
  #
  # 這一條是 reviewer 指出「修法不能只提高時間精度」的那個情形——
  # 承重入口（apply）要重新確認，而不是只靠 question 那次檢查。
  def test_a_second_correction_prepared_before_the_first_applied_is_still_refused
    with_memory do |rt, path, record, evidence|
      a = rt.propose_correction!(target_record_ref: record["record_id"],
                                 correction_kind: "INVALIDATE",
                                 evidence_refs: [evidence], surface: S)
      a_v = rt.verify_correction!(proposal_ref: a["proposal_id"], surface: S)
      a_q = rt.correction_question(proposal_ref: a["proposal_id"],
                                   verification_receipt_ref: a_v["receipt_id"], surface: S)

      b = rt.propose_correction!(target_record_ref: record["record_id"],
                                 correction_kind: "AMEND",
                                 evidence_refs: [evidence], surface: S)
      b_v = rt.verify_correction!(proposal_ref: b["proposal_id"], surface: S)
      # 前置條件：B 在 A 生效**之前**就問過了（否則 propose 那層就擋掉，
      # 這條就測不到 apply 的重查）。
      b_q = rt.correction_question(proposal_ref: b["proposal_id"],
                                   verification_receipt_ref: b_v["receipt_id"], surface: S)
      refute_nil b_q["question"]

      rt.apply_correction!(
        proposal_ref: a["proposal_id"], verification_receipt_ref: a_v["receipt_id"],
        consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                   "question" => a_q["question"], "answer" => "作廢" }, surface: S
      )

      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.apply_correction!(
          proposal_ref: b["proposal_id"], verification_receipt_ref: b_v["receipt_id"],
          consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                     "question" => b_q["question"], "answer" => "再改" }, surface: S
        )
      end
      assert_includes err.message, OMOS::Runtime::CORRECTION_TARGET_NOT_EFFECTIVE

      # 結論：一個 target 只有一張 receipt，而且回報值與投影一致。
      assert_equal 1, raw(path, "MemorySupersessionReceipt").size
      idx = OMOS::EffectiveState.index(rt.read_rows(surface: S))
      assert_equal OMOS::EffectiveState::RECORD_INVALIDATED,
                   OMOS::EffectiveState.for_record(record["record_id"], idx)["state"]
    end
  end

  # 結構性保證：一個 target 只能有一張生效 receipt。
  #
  # review 第 3 輪指出：原本這條**名稱宣稱測 store，實際只搜尋原始碼字串**，
  # 既沒有真的製造競爭，也抓不到半套 acceptance。改成行為測試。
  #
  # 做法：用**兩個獨立的 Runtime 連到同一個 store**，各自在 target 還有效時
  # 走完到 question，然後都 apply。第二個必須被擋，而且不得留下半套。
  def test_two_runtimes_racing_on_the_same_target_produce_only_one_receipt
    with_memory do |rt, path, record, evidence|
      other = OMOS::Runtime.open(path)
      begin
        a = rt.propose_correction!(target_record_ref: record["record_id"],
                                   correction_kind: "INVALIDATE",
                                   evidence_refs: [evidence], surface: S)
        a_v = rt.verify_correction!(proposal_ref: a["proposal_id"], surface: S)
        a_q = rt.correction_question(proposal_ref: a["proposal_id"],
                                     verification_receipt_ref: a_v["receipt_id"], surface: S)

        # 第二個 Runtime 的提案，同樣在 target 還有效時備好。
        b = other.propose_correction!(target_record_ref: record["record_id"],
                                      correction_kind: "AMEND",
                                      evidence_refs: [evidence], surface: S)
        b_v = other.verify_correction!(proposal_ref: b["proposal_id"], surface: S)
        b_q = other.correction_question(proposal_ref: b["proposal_id"],
                                        verification_receipt_ref: b_v["receipt_id"], surface: S)
        # 前置條件：兩邊都真的走到可以 apply 的狀態，否則這條沒製造出競爭。
        refute_nil a_q["question"]
        refute_nil b_q["question"]

        before = raw(path, "AcceptanceReceipt").size
        rt.apply_correction!(
          proposal_ref: a["proposal_id"], verification_receipt_ref: a_v["receipt_id"],
          consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                     "question" => a_q["question"], "answer" => "作廢" }, surface: S
        )

        err = assert_raises(OMOS::Runtime::Rejected) do
          other.apply_correction!(
            proposal_ref: b["proposal_id"], verification_receipt_ref: b_v["receipt_id"],
            consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                       "question" => b_q["question"], "answer" => "再改" }, surface: S
          )
        end
        assert_includes err.message, OMOS::Runtime::CORRECTION_TARGET_NOT_EFFECTIVE

        # 一張 receipt，而且失敗那次不得留下 acceptance。
        assert_equal 1, raw(path, "MemorySupersessionReceipt").size
        assert_equal before + 1, raw(path, "AcceptanceReceipt").size,
                     "只有成功那一次該留下 acceptance"
      ensure
        other.store.close
      end
    end
  end

  # 完全相同的成功請求必須可以重試（網路逾時後的重送）。
  def test_an_identical_successful_request_can_be_retried
    with_memory do |rt, path, record, evidence|
      pr = rt.propose_correction!(target_record_ref: record["record_id"],
                                  correction_kind: "INVALIDATE",
                                  evidence_refs: [evidence], surface: S)
      v = rt.verify_correction!(proposal_ref: pr["proposal_id"], surface: S)
      q = rt.correction_question(proposal_ref: pr["proposal_id"],
                                 verification_receipt_ref: v["receipt_id"], surface: S)
      args = { proposal_ref: pr["proposal_id"], verification_receipt_ref: v["receipt_id"],
               consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                          "question" => q["question"], "answer" => "作廢" }, surface: S }

      first = rt.apply_correction!(**args)
      assert_equal 1, raw(path, "MemorySupersessionReceipt").size, "前置條件：第一次要成功"

      # **隔一秒再重試** ——不是同秒。
      #
      # 我第一版的重放判定比對整個 receipt，但它帶 chronology.created_at，
      # 所以同秒內測會綠、隔一秒就壞（我用變異測出來的）。這與
      # verification／acceptance 兩種 receipt 在 repair-01 P1-4a 被抓到的是
      # 同一個坑，所以這條刻意等過一秒。
      sleep 1.1
      second = rt.apply_correction!(**args)
      assert_equal first[:receipt]["receipt_id"], second[:receipt]["receipt_id"]
      assert_equal true, second[:replayed], "要標明這是重放，不是第二次生效"
      assert_equal first[:receipt].dig("chronology", "created_at"),
                   second[:receipt].dig("chronology", "created_at"),
                   "重放要回第一次那張，時刻保留原值"
      assert_equal 1, raw(path, "MemorySupersessionReceipt").size, "重放不得多一列"
    end
  end

  def journalled_requests(rt)
    rt.operation_log.fetch("operations")
      .count { |o| o["kind"] == OMOS::Runtime::ACCEPTANCE_REQUESTED }
  end

  # --- A9：沒有任何刪除路徑（原始碼斷言）-------------------------------

  def test_nothing_in_the_correction_path_deletes_a_row
    # 更正的實作搬進 runtime/correction_slice.rb 之後，只讀 runtime.rb 對它是盲的：
    # 在切片裡加一行 DELETE，這條照樣 PASS（review 2026-10-08 實測重現）。
    # 所以 runtime 部分用 glob 讀本體＋所有切片。
    lib = File.expand_path("../lib/omos", __dir__)
    files = [File.join(lib, "correction.rb"), File.join(lib, "effective_state.rb"),
             File.join(lib, "runtime.rb"), *Dir[File.join(lib, "runtime/*.rb")].sort]
    assert_operator files.count { |f| f.include?("/runtime/") }, :>=, 2,
                    "切片檔沒被涵蓋到：#{files.inspect}"
    files.each do |file|
      code = File.read(file).lines.reject { |l| l.strip.start_with?("#") }.join
      refute_match(/DELETE\s+FROM\s+memory_rows/i, code,
                   "#{file.sub("#{lib}/", "")} 不得有刪除記憶列的路徑（history_erasure 是 forbidden）")
    end
  end

  # AMEND 與 INVALIDATE 不得帶 new_record_ref。
  #
  # **每一種 kind 用各自的記憶。** 這條原本在同一筆上連續跑兩種，
  # 修掉「已失效不得再更正」之後它就壞了——也就是說它原本是靠那個 bug 才過的。
  def test_only_supersede_carries_a_new_record_ref
    %w[AMEND INVALIDATE].each do |kind|
      with_memory do |rt, _path, record, evidence|
        _p, _v, out = correct!(rt, record["record_id"], evidence, kind: kind,
                                                                  answer: "好 #{kind}")
        refute out[:receipt].key?("new_record_ref"), "#{kind} 不得帶 new_record_ref"
        assert_equal "SUPERSEDED", out[:receipt]["resulting_record_status"] if kind == "AMEND"
        assert_equal "INVALIDATED", out[:receipt]["resulting_record_status"] if kind == "INVALIDATE"
      end
    end
  end

  def recall_request
    { "intent" => "WAL 備份",
      "requester_identity" => { "employee_owner_ref" => OWNER, "tenant_id" => TENANT },
      "requester_scope" => "EMPLOYEE_PRIVATE",
      "ownership_mode" => "EMPLOYEE_CONTROLLED",
      "visibility_scope" => "SELF_ONLY",
      "context_budget" => 4000 }
  end
end
