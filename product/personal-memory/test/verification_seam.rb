# frozen_string_literal: true

# 查核那一刀的回歸（Owner 裁決 2026-10-05「選 A」）。
#
# 這支的重點是**反面**：正面路徑能跑不代表擋得住。每一條 assert 都對應一個
# 已經實測過會發生的失敗形狀，不是「看起來該測的東西」。

require "minitest/autorun"
require "tmpdir"
require "json"
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "omos/runtime"
require "omos/inbox"
require "fileutils"

class VerificationSeamTest < Minitest::Test
  S = "LOCAL_CLI"

  def with_store
    Dir.mktmpdir do |dir|
      path = File.join(dir, "personal.db")
      rt = OMOS::Runtime.open(path)
      yield rt, dir
    end
  end

  # 用 Inbox 造一筆真的 candidate ＋ support link ＋ evidence，
  # **不手捏 fixture** ——手捏的話查核等於在驗我自己寫的假資料。
  def seed(rt, dir, text: "# 決定\n\n改用 WAL。\n")
    src = File.join(dir, "note.md")
    File.write(src, text)
    # memory_kind 必須給：缺了 Inbox 回 NEEDS_CANDIDATE_INPUT 而不自動分類，
    # 那是刻意的（不讓該被 review 的東西安靜地被歸錯類）。
    OMOS::Inbox.import(rt, rt.store.path, src, memory_kind: "DECISION",
                       owner_ref: "urn:omos:employee:matt", tenant_id: "t-x", surface: S)
  end

  def candidate_of(rt)
    rt.read_rows(surface: S).find { |r| r[:kind] == "PersonalMemoryCandidate" }
  end

  def test_verify_issues_receipt_whose_status_is_derived_from_its_own_checks
    with_store do |rt, dir|
      seed(rt, dir)
      cand = candidate_of(rt)
      receipt = rt.verify_candidate!(candidate_ref: cand[:row_id], surface: S)

      assert_equal "PASS", receipt["verification_status"]
      refute_empty receipt["checks"]
      assert receipt["checks"].all? { |c| c["outcome"] == "PASS" }
      # issued_by 是 runtime 的 surface，不是呼叫端給的字串
      assert_equal "LOCAL_CLI", receipt["issued_by"]
      # 每一條 check 都要說它解析了什麼——沒有 resolved_ref 的 check 是空話
      assert receipt["checks"].all? { |c| !c["resolved_ref"].to_s.strip.empty? }
    end
  end

  def test_missing_evidence_flips_the_receipt_to_fail
    with_store do |rt, dir|
      seed(rt, dir)
      FileUtils.rm_rf(OMOS::EvidenceSnapshot.root(rt.store.path))
      receipt = rt.verify_candidate!(candidate_ref: candidate_of(rt)[:row_id], surface: S)

      assert_equal "FAIL", receipt["verification_status"]
      failed = receipt["checks"].select { |c| c["outcome"] == "FAIL" }.map { |c| c["check_id"] }
      assert_includes failed, OMOS::Verification::CHECK_LINK_RESOLVES
    end
  end

  def test_caller_cannot_write_a_receipt_through_generic_write
    with_store do |rt, dir|
      seed(rt, dir)
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.write_row(kind: "VerificationReceipt", surface: S, idempotency_key: "forge",
                     resource: { "verification_status" => "PASS" })
      end
      assert_includes err.message, OMOS::Runtime::RECEIPT_CALLER_ISSUED
    end
  end

  # **最重要的一條**：status 與 checks 不一致的 nominal receipt 必須被契約擋掉。
  # 通用的 required_fields 檢查會讓它通過，所以這條守的是 status_derivation_rule。
  def test_receipt_claiming_pass_with_a_failing_check_is_rejected_by_the_contract
    with_store do |rt, dir|
      seed(rt, dir)
      FileUtils.rm_rf(OMOS::EvidenceSnapshot.root(rt.store.path))
      real = rt.verify_candidate!(candidate_ref: candidate_of(rt)[:row_id], surface: S)
      assert_equal "FAIL", real["verification_status"]

      forged = real.merge("verification_status" => "PASS")
      problems = OMOS::Contract.resource_problem("VerificationReceipt", forged,
                                                 rt.read_rows(surface: S))
      refute_nil problems, "宣稱 PASS 但 checks 有 FAIL 的 receipt 必須被拒"
      assert_match(/不一致/, problems.join(" "))
    end
  end

  def test_empty_checks_is_rejected
    with_store do |rt, dir|
      seed(rt, dir)
      real = rt.verify_candidate!(candidate_ref: candidate_of(rt)[:row_id], surface: S)
      hollow = real.merge("checks" => [], "verification_status" => "FAIL")
      problems = OMOS::Contract.resource_problem("VerificationReceipt", hollow,
                                                 rt.read_rows(surface: S))
      refute_nil problems, "空 checks 的 receipt 等於沒有查核紀錄，必須被拒"
    end
  end

  def test_receipt_issued_for_another_candidate_is_rejected_as_replay
    with_store do |rt, dir|
      seed(rt, dir)
      cand = candidate_of(rt)
      real = rt.verify_candidate!(candidate_ref: cand[:row_id], surface: S)

      other = { "candidate_id" => "urn:omos:personal-memory:candidate:" \
                                  "0190ffff-0000-7000-8000-000000000000",
                "tenant_id" => real["tenant_id"],
                "employee_owner_ref" => real["employee_owner_ref"] }
      problem = OMOS::Verification.receipt_problem(real, candidate: other)
      refute_nil problem, "A 的 receipt 當 B 的支撐必須被擋"
      assert_match(/重放/, problem)
    end
  end

  def test_resolve_requires_the_receipt_to_exist_not_merely_be_well_formed
    with_store do |rt, dir|
      seed(rt, dir)
      cand = candidate_of(rt)
      ghost = "urn:omos:personal-memory:verification-receipt:" \
              "0190ffff-1111-7000-8000-000000000000"
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.resolve_verification_receipt!(receipt_ref: ghost, candidate_ref: cand[:row_id],
                                         surface: S)
      end
      # 形狀合法但不存在 → 必須拒。present? 會讓它過。
      assert_includes err.message, "PMR_VERIFICATION_RECEIPT_UNKNOWN"
    end
  end

  def test_reverifying_the_same_candidate_is_idempotent_not_a_second_row
    with_store do |rt, dir|
      seed(rt, dir)
      cand = candidate_of(rt)
      first = rt.verify_candidate!(candidate_ref: cand[:row_id], surface: S)
      before = rt.read_rows(surface: S).count { |r| r[:kind] == "VerificationReceipt" }
      second = rt.verify_candidate!(candidate_ref: cand[:row_id], surface: S)
      after = rt.read_rows(surface: S).count { |r| r[:kind] == "VerificationReceipt" }

      assert_equal first["receipt_id"], second["receipt_id"]
      assert_equal before, after, "同樣結論的重複查核不得多出一列"
    end
  end

  # review NO_GO P1-4a：receipt_id 的 digest 不含 issued_at，但列的 canonical 含它。
  # 上一條測試兩次呼叫在同一秒內，issued_at 相同，所以拿掉「重放既有那張」那行也會過。
  # 這條把第二次查核的時鐘撥到不同秒，才真的讓那行承重。
  def test_reverifying_in_a_later_second_replays_the_first_receipt
    with_store do |rt, dir|
      seed(rt, dir)
      cand = candidate_of(rt)
      t0 = Time.utc(2026, 10, 12, 0, 0, 0)
      # journal 寫入也會呼叫 now，所以不能用「第 N 次呼叫回第 N 個時間」；
      # 改成呼叫前明確設定「現在」。
      clock = t0
      rt.define_singleton_method(:now) { clock.iso8601 }

      first = rt.verify_candidate!(candidate_ref: cand[:row_id], surface: S)
      before = rt.read_rows(surface: S).count { |r| r[:kind] == "VerificationReceipt" }
      clock = t0 + 2
      second = rt.verify_candidate!(candidate_ref: cand[:row_id], surface: S)
      after = rt.read_rows(surface: S).count { |r| r[:kind] == "VerificationReceipt" }

      assert_equal t0.iso8601, first["issued_at"], "時鐘注入沒有生效，這條測試就沒有意義"
      assert_equal first["receipt_id"], second["receipt_id"]
      assert_equal first["issued_at"], second["issued_at"],
                   "重放要回第一次查核的 issued_at（那才是事實），不是第二次的時刻"
      assert_equal before, after, "跨秒的重複查核不得多出一列"
    end
  end

  def test_unknown_candidate_fails_closed
    with_store do |rt, _dir|
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.verify_candidate!(candidate_ref: "urn:omos:personal-memory:candidate:" \
                                            "0190ffff-2222-7000-8000-000000000000",
                             surface: S)
      end
      assert_includes err.message, OMOS::Runtime::CANDIDATE_UNKNOWN
    end
  end

  # 查核不得讀模型信心值（core_invariant MODEL_CONFIDENCE_NE_VERIFICATION）。
  # 用原始碼斷言，不用執行反證——執行只能證明這次沒讀。
  def test_verification_module_never_reads_a_confidence_field
    src = File.read(File.expand_path("../lib/omos/verification.rb", __dir__))
    %w[model_confidence confidence model_score].each do |field|
      refute_match(/\["#{field}"\]/, src, "查核不得讀 #{field}")
    end
  end
end
