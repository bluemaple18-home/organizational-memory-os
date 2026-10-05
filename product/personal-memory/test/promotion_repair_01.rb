# frozen_string_literal: true

# repair-01：第一輪 review 的五條 P1 的回歸測試。
#
# **每一條都對應 reviewer 實際跑出來的繞法**，不是「看起來該測的東西」。
# 上一版的綠燈之所以是假的，是因為測試沒走正式入口——所以這裡每一條都
# 從 public API 或 generic write 進去，不呼叫內部 helper。

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "minitest/autorun"
require "tmpdir"
require "json"
require "sqlite3"
require "fileutils"
require "omos/runtime"
require "omos/inbox"

class PromotionRepair01Test < Minitest::Test
  S = "LOCAL_CLI"
  OWNER = "urn:omos:employee:matt"
  TENANT = "t-x"

  def with_seeded
    Dir.mktmpdir do |dir|
      path = File.join(dir, "personal.db")
      rt = OMOS::Runtime.open(path)
      src = File.join(dir, "n.md")
      File.write(src, "# 改用 WAL\n\n要支援一邊寫一邊讀。\n")
      OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                        owner_ref: OWNER, tenant_id: TENANT, surface: S)
      cand = rt.read_rows(surface: S).find { |r| r[:kind] == "PersonalMemoryCandidate" }
      yield rt, path, cand[:row_id]
    end
  end

  def raw_count(path, kind)
    db = SQLite3::Database.new(path, readonly: true)
    db.execute("SELECT COUNT(*) FROM memory_rows WHERE kind = ?", [kind])[0][0]
  ensure
    db&.close
  end

  # --- P1-1 ------------------------------------------------------------
  # 上一版 `reject_caller_issued_acceptance!` 有定義但從未呼叫，而測試只打
  # `Contract.resource_problem`，所以完全沒覆蓋 generic write 那條路。
  def test_generic_write_cannot_forge_an_acceptance_receipt
    with_seeded do |rt, path, cand_ref|
      receipt = rt.verify_candidate!(candidate_ref: cand_ref, surface: S)
      forged = { "acceptance_ref" => "urn:omos:personal-memory:acceptance-receipt:" \
                                     "0190ffff-0000-7000-8000-000000000001",
                 "tenant_id" => TENANT, "employee_owner_ref" => OWNER,
                 "subject_candidate_ref" => cand_ref,
                 "verification_receipt_ref" => receipt["receipt_id"],
                 "question" => "要收進記憶嗎？［#{cand_ref}］", "answer" => "（模型編的）",
                 "decided_by" => "USER", "decision" => "ACCEPTED",
                 "issued_by" => "CALLER_FORGED", "issued_at" => "2026-01-01T00:00:00Z" }

      err = assert_raises(OMOS::Runtime::Rejected) do
        # **走正式的 public write 入口**，不是內部 helper。
        rt.write_row(kind: "AcceptanceReceipt", resource: forged,
                     idempotency_key: "forge", surface: S)
      end
      assert_includes err.message, OMOS::Runtime::ACCEPTANCE_CALLER_ISSUED
      assert_equal 0, raw_count(path, "AcceptanceReceipt")
    end
  end

  def test_generic_write_cannot_forge_a_verification_receipt_either
    with_seeded do |rt, path, _cand_ref|
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.write_row(kind: "VerificationReceipt", resource: { "verification_status" => "PASS" },
                     idempotency_key: "forge", surface: S)
      end
      assert_includes err.message, OMOS::Runtime::RECEIPT_CALLER_ISSUED
      assert_equal 0, raw_count(path, "VerificationReceipt")
    end
  end

  # --- P1-2 ------------------------------------------------------------
  def test_cannot_accept_without_having_been_asked
    with_seeded do |rt, path, cand_ref|
      receipt = rt.verify_candidate!(candidate_ref: cand_ref, surface: S)
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.accept_candidate!(
          candidate_ref: cand_ref, verification_receipt_ref: receipt["receipt_id"],
          # 呼叫端自己組一句含 candidate ref 的問話——上一版這樣就過了。
          consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                     "question" => "要把這筆正式收進你的記憶嗎？［#{cand_ref}］",
                     "answer" => "好" },
          surface: S
        )
      end
      assert_includes err.message, OMOS::Runtime::ACCEPTANCE_WITHOUT_REQUEST
      assert_equal 0, raw_count(path, "PersonalMemoryRecord")
    end
  end

  def test_the_answer_must_match_the_question_that_was_actually_asked
    with_seeded do |rt, path, cand_ref|
      receipt = rt.verify_candidate!(candidate_ref: cand_ref, surface: S)
      asked = rt.acceptance_question(candidate_ref: cand_ref,
                                     verification_receipt_ref: receipt["receipt_id"], surface: S)
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.accept_candidate!(
          candidate_ref: cand_ref, verification_receipt_ref: receipt["receipt_id"],
          # 只多一個字。
          consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                     "question" => "#{asked["question"]}？", "answer" => "好" },
          surface: S
        )
      end
      assert_includes err.message, OMOS::Runtime::ACCEPTANCE_WITHOUT_REQUEST
      assert_equal 0, raw_count(path, "PersonalMemoryRecord")
    end
  end

  def test_the_official_flow_still_works
    with_seeded do |rt, path, cand_ref|
      receipt = rt.verify_candidate!(candidate_ref: cand_ref, surface: S)
      asked = rt.acceptance_question(candidate_ref: cand_ref,
                                     verification_receipt_ref: receipt["receipt_id"], surface: S)
      out = rt.accept_candidate!(
        candidate_ref: cand_ref, verification_receipt_ref: receipt["receipt_id"],
        consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                   "question" => asked["question"], "answer" => "好，留著" },
        surface: S
      )
      refute_nil out[:record]
      assert_equal 1, raw_count(path, "PersonalMemoryRecord")
    end
  end

  # 被送出去的問句要留在 journal，而且**不得宣稱 committed**——它什麼都沒落地。
  def test_the_request_is_journalled_and_does_not_claim_a_transaction
    with_seeded do |rt, _path, cand_ref|
      receipt = rt.verify_candidate!(candidate_ref: cand_ref, surface: S)
      rt.acceptance_question(candidate_ref: cand_ref,
                             verification_receipt_ref: receipt["receipt_id"], surface: S)

      ops = rt.operation_log.fetch("operations")
      asked = ops.select { |o| o["kind"] == OMOS::Runtime::ACCEPTANCE_REQUESTED }
      assert_equal 1, asked.size
      assert_equal cand_ref, asked.first.dig("request", "subject_candidate_ref")
      refute asked.first.key?("transaction"),
             "ACCEPTANCE_REQUESTED 什麼都沒落地，不得宣稱 committed"
    end
  end

  # --- P1-3 ------------------------------------------------------------
  # 上一版 runtime 沒 require review_queue，但測試先 require 了，所以遮住
  # 正式入口會 NameError 的問題。這條**只載入產品自己的入口**。
  def test_the_production_load_chain_is_self_sufficient
    script = <<~RUBY
      $LOAD_PATH.unshift(#{File.expand_path("../lib", __dir__).inspect})
      require "omos/runtime"
      # 只靠 runtime 自己的 require，不額外補依賴。
      raise "ReviewQueue 沒被 runtime 的載入鏈帶進來" unless defined?(OMOS::ReviewQueue)
      print "OK"
    RUBY
      out = IO.popen([RbConfig.ruby, "-e", script], err: [:child, :out], &:read)
      assert_equal "OK", out.strip, out
  end

  # --- P1-4a ------------------------------------------------------------
  # id 的 digest 不含 issued_at 但 canonical 含它，所以隔一秒重查會算出同一個
  # id、不同的內容。上一版那條「idempotent」測試會綠純粹因為跑在同一秒。
  def test_reverifying_later_replays_the_first_receipt_instead_of_rewriting_it
    with_seeded do |rt, path, cand_ref|
      first = rt.verify_candidate!(candidate_ref: cand_ref, surface: S)
      sleep 1.1
      second = rt.verify_candidate!(candidate_ref: cand_ref, surface: S)

      assert_equal first["receipt_id"], second["receipt_id"]
      assert_equal first["issued_at"], second["issued_at"],
                   "issued_at 要保留第一次查核的時刻——那才是事實"
      assert_equal 1, raw_count(path, "VerificationReceipt")
    end
  end

  def test_reaccepting_the_same_answer_later_is_idempotent
    with_seeded do |rt, path, cand_ref|
      receipt = rt.verify_candidate!(candidate_ref: cand_ref, surface: S)
      asked = rt.acceptance_question(candidate_ref: cand_ref,
                                     verification_receipt_ref: receipt["receipt_id"], surface: S)
      consent = { "decision" => "ACCEPTED", "decided_by" => "USER",
                  "question" => asked["question"], "answer" => "好" }
      a = rt.accept_candidate!(candidate_ref: cand_ref,
                               verification_receipt_ref: receipt["receipt_id"],
                               consent: consent, surface: S)
      sleep 1.1
      b = rt.accept_candidate!(candidate_ref: cand_ref,
                               verification_receipt_ref: receipt["receipt_id"],
                               consent: consent, surface: S)

      assert_equal a[:acceptance]["acceptance_ref"], b[:acceptance]["acceptance_ref"]
      assert_equal a[:acceptance]["issued_at"], b[:acceptance]["issued_at"]
      assert_equal 1, raw_count(path, "AcceptanceReceipt")
      assert_equal 1, raw_count(path, "PersonalMemoryRecord")
    end
  end

  # --- P1-4b ------------------------------------------------------------
  # acceptance、Record 自己的 support links、Record 必須一起落地或一起不落地。
  def test_a_failure_midway_leaves_nothing_behind
    with_seeded do |rt, path, cand_ref|
      receipt = rt.verify_candidate!(candidate_ref: cand_ref, surface: S)
      asked = rt.acceptance_question(candidate_ref: cand_ref,
                                     verification_receipt_ref: receipt["receipt_id"], surface: S)

      # 注入：交易裡第二個 INSERT 失敗。
      calls = 0
      real_db = rt.store.db
      real_db.define_singleton_method(:execute) do |*args, **kwargs|
        if args[0].to_s.start_with?("INSERT INTO memory_rows")
          calls += 1
          raise SQLite3::SQLException, "注入的中途失敗" if calls == 2
        end
        super(*args, **kwargs)
      end

      assert_raises(SQLite3::SQLException) do
        rt.accept_candidate!(
          candidate_ref: cand_ref, verification_receipt_ref: receipt["receipt_id"],
          consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                     "question" => asked["question"], "answer" => "好" },
          surface: S
        )
      end

      assert_equal 0, raw_count(path, "AcceptanceReceipt"), "半套狀態：acceptance 留下來了"
      assert_equal 0, raw_count(path, "PersonalMemoryRecord")
    end
  end

  # --- P1-5 ------------------------------------------------------------
  # 上一版 resolver 只查 evidence_ref，所以換成不存在的 SourceAnchor 仍得 PASS。
  def test_a_source_anchor_that_does_not_resolve_fails_verification
    with_seeded do |rt, path, cand_ref|
      root = OMOS::EvidenceSnapshot.root(path)
      Dir.children(root).each do |d|
        f = File.join(root, d, "envelope.json")
        next unless File.file?(f)

        env = JSON.parse(File.read(f))
        env["source_anchor_ref"] = "urn:omos:source-anchor:0190ffff-0000-7000-8000-000000000099"
        File.write(f, JSON.generate(env))
      end

      receipt = rt.verify_candidate!(candidate_ref: cand_ref, surface: S)
      assert_equal "FAIL", receipt["verification_status"]
      failed = receipt["checks"].select { |c| c["outcome"] == "FAIL" }.map { |c| c["check_id"] }
      assert_includes failed, OMOS::Verification::CHECK_LINK_RESOLVES
    end
  end

  def test_a_mismatched_anchor_profile_fails_verification
    with_seeded do |rt, path, cand_ref|
      root = OMOS::EvidenceSnapshot.root(path)
      Dir.children(root).each do |d|
        f = File.join(root, d, "envelope.json")
        next unless File.file?(f)

        env = JSON.parse(File.read(f))
        env["source_anchor_profile"] = "SOMETHING_ELSE_V9"
        File.write(f, JSON.generate(env))
      end

      receipt = rt.verify_candidate!(candidate_ref: cand_ref, surface: S)
      assert_equal "FAIL", receipt["verification_status"],
                   "evidence 與 anchor 必須屬於同一份 snapshot／profile"
    end
  end
end
