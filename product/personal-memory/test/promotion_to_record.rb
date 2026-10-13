# frozen_string_literal: true

# 「提案 → 記憶」那一刀的驗收（Owner 裁決 2026-10-05「選 A」）。
#
# Owner 明定：「驗收必須證明同意後真的產生 Record，且能讀回內容與查核、
# 確認紀錄，不能只改狀態或顯示成功。」
#
# 所以**正面斷言全部繞過產品 API，直接開 SQLite 讀**。產品自己的 read 路徑
# 說「有了」不算證據——那正是「只顯示成功」。

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "minitest/autorun"
require "tmpdir"
require "json"
require "sqlite3"
require "fileutils"
require "time"
require "omos/runtime"
require "omos/inbox"
require "omos/review_queue"
require "omos/review_ledger"

class PromotionToRecordTest < Minitest::Test
  S = "LOCAL_CLI"
  OWNER = "urn:omos:employee:matt"
  TENANT = "t-x"

  # **同一個固定時鐘**：資料建立時間與回顧時間都從這裡來，不依賴真實時鐘。
  # 以前資料用真實時鐘建立、回顧時間卻寫死 2026-10-10，真實時間一過該期 anchor
  # （2026-10-09 16:00+08:00），候選就被判成「尚未到期」，測試隨日期變紅。
  # REVIEW_AT 所屬期的 anchor 必須不早於 SEED_AT（見 test_the_test_clock_…）。
  SEED_AT = Time.utc(2026, 10, 5, 9)
  REVIEW_AT = Time.utc(2026, 10, 10, 9)

  def with_seeded
    Dir.mktmpdir do |dir|
      path = File.join(dir, "personal.db")
      rt = OMOS::Runtime.open(path)
      src = File.join(dir, "note.md")
      File.write(src, "# 改用 WAL\n\n要支援一邊寫一邊讀。\n")
      OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                        owner_ref: OWNER, tenant_id: TENANT, surface: S,
                                        now: SEED_AT)
      cand = rt.read_rows(surface: S).find { |r| r[:kind] == "PersonalMemoryCandidate" }
      yield rt, path, cand[:row_id]
    end
  end

  # 直接讀 SQLite，不經產品的 read。
  def raw_rows(path, kind)
    db = SQLite3::Database.new(path, readonly: true)
    db.execute("SELECT resource_json FROM memory_rows WHERE kind = ?", [kind])
      .map { |r| JSON.parse(r[0]) }
  ensure
    db&.close
  end

  def verified(rt, cand_ref)
    rt.verify_candidate!(candidate_ref: cand_ref, surface: S)
  end

  def agree(rt, cand_ref, receipt, answer: "好，收進來")
    q = rt.acceptance_question(candidate_ref: cand_ref,
                               verification_receipt_ref: receipt["receipt_id"], surface: S)
    rt.accept_candidate!(candidate_ref: cand_ref, verification_receipt_ref: receipt["receipt_id"],
                         consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                                    "question" => q["question"], "answer" => answer },
                         surface: S)
  end

  # --- A1～A4：同意之後，東西真的在資料庫裡，而且讀得回來 ----------------

  def test_agreeing_creates_a_record_row_in_sqlite_not_just_a_status
    with_seeded do |rt, path, cand_ref|
      assert_empty raw_rows(path, "PersonalMemoryRecord"), "同意之前不該有 Record"
      agree(rt, cand_ref, verified(rt, cand_ref))

      records = raw_rows(path, "PersonalMemoryRecord")
      assert_equal 1, records.size, "同意之後資料庫裡必須真的有一筆 Record"
      assert_equal "ACTIVE", records.first["record_status"]
      assert_equal cand_ref, records.first["origin_candidate_ref"]
    end
  end

  def test_the_records_content_is_readable_back_from_sqlite
    with_seeded do |rt, path, cand_ref|
      agree(rt, cand_ref, verified(rt, cand_ref))
      record = raw_rows(path, "PersonalMemoryRecord").first
      content = record.dig("content", "statement_or_structured_content")

      refute_nil content, "Record 必須讀得回內容，不是只有 ref"
      assert_includes content, "WAL"
    end
  end

  def test_the_verification_record_is_readable_back_from_sqlite
    with_seeded do |rt, path, cand_ref|
      agree(rt, cand_ref, verified(rt, cand_ref))
      record = raw_rows(path, "PersonalMemoryRecord").first
      ref = record.dig("governance", "verification_receipt_ref")

      receipt = raw_rows(path, "VerificationReceipt").find { |r| r["receipt_id"] == ref }
      refute_nil receipt, "Record 指的查核憑證必須在資料庫裡解析得到"
      assert_equal "PASS", receipt["verification_status"]
      refute_empty receipt["checks"], "必須讀得回實際跑過哪些查核"
      assert receipt["checks"].all? { |c| !c["resolved_ref"].to_s.empty? }
    end
  end

  def test_the_acceptance_record_is_readable_back_with_the_users_own_words
    with_seeded do |rt, path, cand_ref|
      agree(rt, cand_ref, verified(rt, cand_ref), answer: "對，這筆要留著")
      record = raw_rows(path, "PersonalMemoryRecord").first
      ref = record.dig("governance", "personal_acceptance_ref")

      acceptance = raw_rows(path, "AcceptanceReceipt").find { |r| r["acceptance_ref"] == ref }
      refute_nil acceptance, "Record 指的確認紀錄必須在資料庫裡解析得到"
      assert_equal "ACCEPTED", acceptance["decision"]
      assert_equal "USER", acceptance["decided_by"]
      assert_equal "對，這筆要留著", acceptance["answer"], "必須讀得回使用者的原話"
      assert_includes acceptance["question"], cand_ref, "問句必須指名是哪一筆"
    end
  end

  # --- A5／A6：沒回答、拒絕 → 保留為提案，沒有 Record -------------------

  def test_not_answering_leaves_it_a_proposal_with_no_record
    with_seeded do |rt, path, cand_ref|
      receipt = verified(rt, cand_ref)
      # 只問、不答。
      rt.acceptance_question(candidate_ref: cand_ref,
                             verification_receipt_ref: receipt["receipt_id"], surface: S)

      assert_empty raw_rows(path, "PersonalMemoryRecord"), "沒回答不得產生 Record"
      assert_empty raw_rows(path, "AcceptanceReceipt"), "沒回答不得產生確認紀錄"
      assert_equal "PROPOSED", raw_rows(path, "PersonalMemoryCandidate").first["candidate_status"]
    end
  end

  def test_declining_leaves_it_a_proposal_with_no_record_but_keeps_the_trace
    with_seeded do |rt, path, cand_ref|
      receipt = verified(rt, cand_ref)
      q = rt.acceptance_question(candidate_ref: cand_ref,
                                 verification_receipt_ref: receipt["receipt_id"], surface: S)
      out = rt.accept_candidate!(
        candidate_ref: cand_ref, verification_receipt_ref: receipt["receipt_id"],
        consent: { "decision" => "DECLINED", "decided_by" => "USER",
                   "question" => q["question"], "answer" => "不用，這筆不要" },
        surface: S
      )

      assert_nil out[:record], "拒絕不得產生 Record"
      assert_empty raw_rows(path, "PersonalMemoryRecord")
      # 但「問過了、被拒了」是事實，要留痕。
      declined = raw_rows(path, "AcceptanceReceipt")
      assert_equal 1, declined.size
      assert_equal "DECLINED", declined.first["decision"]
      assert_equal "不用，這筆不要", declined.first["answer"]
      assert_equal "PROPOSED", raw_rows(path, "PersonalMemoryCandidate").first["candidate_status"]
    end
  end

  # 前置條件寫成斷言：資料建立時間不得晚於回顧時間所屬期的 anchor，
  # 否則 ReviewQueue.due 會把它判成「尚未到期」，後面的「待回顧清單」斷言就沒有意義。
  def test_the_test_clock_puts_the_seed_before_the_review_anchor
    anchor = Time.parse(OMOS::ReviewQueue.period_for(REVIEW_AT)[:scheduled_anchor_at])
    assert_operator SEED_AT, :<=, anchor
    assert_operator anchor, :<=, REVIEW_AT
  end

  # --- A7：三件事都不等於同意 -------------------------------------------

  def test_neither_starting_a_review_nor_saving_an_interview_nor_closing_out_creates_a_record
    with_seeded do |rt, path, cand_ref|
      verified(rt, cand_ref)

      # 1. 開始回顧：產生待回顧清單
      due = OMOS::ReviewQueue.due(rt, now: REVIEW_AT, surface: S)
      refute_empty due[:items], "前置條件：這筆應該出現在待回顧清單裡"

      # 2＋3. 保存問答並完成關帳（G1 的既有路徑）
      interview = { "questions" => ["這筆要不要標成需要公司知道？"],
                    "answers" => ["不用"],
                    "decided_by" => { cand_ref => "USER" } }
      # now 要與上面算 due 的時刻一致，否則 period 還沒開始會被擋下來。
      closeout = OMOS::ReviewLedger.build_done(
        rt, due, { cand_ref => "UNSEEN" }, now: REVIEW_AT,
        interview: interview, surface: S
      )
      rt.commit_closeout(closeout: closeout, surface: S)

      # 關帳成功了，但那**不是**同意升格。
      assert_empty raw_rows(path, "PersonalMemoryRecord"),
                   "完成關帳不得產生 Record"
      assert_empty raw_rows(path, "AcceptanceReceipt"),
                   "保存問答與完成關帳都不得產生確認紀錄"
    end
  end

  # --- A8／A9：重放與偽造 -----------------------------------------------

  def test_a_receipt_for_another_candidate_cannot_be_used_to_accept_this_one
    with_seeded do |rt, path, cand_ref|
      first = verified(rt, cand_ref)

      # 第二筆 candidate
      dir = File.dirname(path)
      other_src = File.join(dir, "other.md")
      File.write(other_src, "# 另一件事\n\n完全不同的內容。\n")
      OMOS::Inbox.import(rt, path, other_src, memory_kind: "DECISION",
                                              owner_ref: OWNER, tenant_id: TENANT, surface: S)
      other = rt.read_rows(surface: S)
                .select { |r| r[:kind] == "PersonalMemoryCandidate" }
                .map { |r| r[:row_id] }.reject { |id| id == cand_ref }.first
      refute_nil other

      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.accept_candidate!(
          candidate_ref: other, verification_receipt_ref: first["receipt_id"],
          consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                     "question" => "要把這筆正式收進你的記憶嗎？［#{other}］",
                     "answer" => "好" },
          surface: S
        )
      end
      assert_includes err.message, "PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT"
      assert_empty raw_rows(path, "PersonalMemoryRecord")
    end
  end

  def test_generic_write_still_cannot_create_a_record
    with_seeded do |rt, path, _cand_ref|
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.write_row(kind: "PersonalMemoryRecord", surface: S, idempotency_key: "forge",
                     resource: { "record_id" => "x" })
      end
      assert_includes err.message, OMOS::Runtime::RECORD_UNAVAILABLE
      assert_empty raw_rows(path, "PersonalMemoryRecord")
    end
  end

  def test_generic_write_still_cannot_create_an_acceptance_receipt
    with_seeded do |rt, path, cand_ref|
      receipt = verified(rt, cand_ref)
      forged = { "acceptance_ref" => "urn:omos:personal-memory:acceptance-receipt:" \
                                     "0190ffff-0000-7000-8000-000000000000",
                 "tenant_id" => TENANT, "employee_owner_ref" => OWNER,
                 "subject_candidate_ref" => cand_ref,
                 "verification_receipt_ref" => receipt["receipt_id"],
                 "question" => "要收進記憶嗎？［#{cand_ref}］", "answer" => "好",
                 "decided_by" => "AI", "decision" => "ACCEPTED",
                 "issued_by" => "LOCAL_CLI", "issued_at" => "2026-10-05T00:00:00Z" }
      problems = OMOS::Contract.resource_problem("AcceptanceReceipt", forged,
                                                 rt.read_rows(surface: S))
      refute_nil problems, "decided_by=AI 的確認紀錄必須被契約拒絕"
      assert_match(/decided_by/, problems.join(" "))
      assert_empty raw_rows(path, "AcceptanceReceipt")
    end
  end

  def test_ai_cannot_consent_on_the_users_behalf
    with_seeded do |rt, path, cand_ref|
      receipt = verified(rt, cand_ref)
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.accept_candidate!(
          candidate_ref: cand_ref, verification_receipt_ref: receipt["receipt_id"],
          consent: { "decision" => "ACCEPTED", "decided_by" => "AI",
                     "question" => "要收進記憶嗎？［#{cand_ref}］", "answer" => "我覺得可以" },
          surface: S
        )
      end
      assert_includes err.message, OMOS::Runtime::ACCEPTANCE_NOT_GIVEN
      assert_empty raw_rows(path, "PersonalMemoryRecord")
    end
  end

  def test_a_generic_question_cannot_stand_in_for_per_item_consent
    with_seeded do |rt, path, cand_ref|
      receipt = verified(rt, cand_ref)
      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.accept_candidate!(
          candidate_ref: cand_ref, verification_receipt_ref: receipt["receipt_id"],
          # 一句沒有指名任何一筆的通用問話。
          consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                     "question" => "這些都要收進記憶嗎？", "answer" => "都要" },
          surface: S
        )
      end
      assert_includes err.message, OMOS::Runtime::ACCEPTANCE_NOT_GIVEN
      assert_empty raw_rows(path, "PersonalMemoryRecord")
    end
  end

  def test_asking_is_refused_when_verification_did_not_pass
    with_seeded do |rt, path, cand_ref|
      FileUtils.rm_rf(OMOS::EvidenceSnapshot.root(path))
      receipt = verified(rt, cand_ref)
      assert_equal "FAIL", receipt["verification_status"]

      err = assert_raises(OMOS::Runtime::Rejected) do
        rt.acceptance_question(candidate_ref: cand_ref,
                               verification_receipt_ref: receipt["receipt_id"], surface: S)
      end
      assert_includes err.message, "PMR_VERIFICATION_NOT_PASSED"
    end
  end

  # --- 升格之後不再重複問 -----------------------------------------------

  def test_a_promoted_candidate_is_no_longer_proposed_for_review
    with_seeded do |rt, _path, cand_ref|
      before = OMOS::ReviewQueue.due(rt, now: REVIEW_AT, surface: S)[:items]
      assert(before.any? { |i| i["candidate_id"] == cand_ref })

      agree(rt, cand_ref, verified(rt, cand_ref))

      after = OMOS::ReviewQueue.due(rt, now: REVIEW_AT, surface: S)[:items]
      refute(after.any? { |i| i["candidate_id"] == cand_ref },
             "已升格的 candidate 不得再被提案，否則同意過也會每週被重複問")
    end
  end

  # 只有一條路徑建立 Record——原始碼斷言，不用執行反證。
  def test_only_one_call_site_creates_a_record_row
    # 讀 runtime.rb **加上** runtime/ 底下所有切片。重構把升格搬進
    # runtime/acceptance_slice.rb 之後，只讀 runtime.rb 會得到 0 個呼叫點，
    # 而底下的 refute 也變成空轉——第二條建立 Record 的路徑躲進切片就看不見。
    files = [File.expand_path("../lib/omos/runtime.rb", __dir__),
             *Dir[File.expand_path("../lib/omos/runtime/*.rb", __dir__)].sort]
    assert_operator files.size, :>=, 3, "切片檔沒被涵蓋到：#{files.inspect}"
    src = files.map { |f| File.read(f) }.join("\n")
    # repair-01 之後落地改走 prepare_row! ＋ commit_prepared!，所以形狀變了。
    # 斷言的意圖不變：**整支 runtime 裡提到 RECORD_KIND 的寫入點只能有一個**。
    sites = src.scan(/prepare_row!\(kind: RECORD_KIND/).size
    assert_equal 1, sites, "建立 Record 的呼叫點必須只有一個（materializer）"
    refute_match(/insert_row!\(kind: RECORD_KIND/, src, "Record 不得走單列落地路徑")
  end
end
