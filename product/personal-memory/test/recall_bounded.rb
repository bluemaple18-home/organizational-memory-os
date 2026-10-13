# frozen_string_literal: true

# 召回（SSP-292）與共用的 effective-state 投影。
#
# 這支守的核心是**形狀**，不是檢索品質：契約禁止「撈全部再讓模型自己挑」，
# 所以每一條都在問「有沒有退化成那個形狀」。

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "minitest/autorun"
require "tmpdir"
require "json"
require "sqlite3"
require "time"
require "omos/runtime"
require "omos/inbox"
require "omos/review_queue"

class RecallBoundedTest < Minitest::Test
  S = "LOCAL_CLI"
  OWNER = "urn:omos:employee:matt"
  TENANT = "t-x"

  # **同一個固定時鐘**：週回顧佇列的測試，資料建立時間與回顧時間都從這裡來。
  # 以前資料用真實時鐘建立、回顧時間卻寫死 2026-10-10，真實時間一過該期 anchor
  # （2026-10-09 16:00+08:00）就變紅。前置條件見 test_the_test_clock_…。
  SEED_AT = Time.utc(2026, 10, 5, 9)
  REVIEW_AT = Time.utc(2026, 10, 10, 9)

  BASE = { "requester_identity" => { "employee_owner_ref" => OWNER, "tenant_id" => TENANT },
           "requester_scope" => "EMPLOYEE_PRIVATE",
           "ownership_mode" => "EMPLOYEE_CONTROLLED",
           "visibility_scope" => "SELF_ONLY",
           "context_budget" => 4000 }.freeze

  def with_store
    Dir.mktmpdir do |dir|
      path = File.join(dir, "personal.db")
      yield OMOS::Runtime.open(path), path, dir
    end
  end

  # 週回顧佇列相關的測試要傳 `at: SEED_AT`，讓資料建立時間與 REVIEW_AT 來自同一個固定時鐘。
  # 其他測試不傳，維持原本的真實時鐘（它們的排序斷言不依賴固定時間）。
  def seed(rt, path, dir, name, body, kind: "DECISION", at: nil)
    src = File.join(dir, name)
    File.write(src, body)
    OMOS::Inbox.import(rt, path, src, memory_kind: kind,
                                      owner_ref: OWNER, tenant_id: TENANT, surface: S,
                                      **(at ? { now: at } : {}))
    rt.read_rows(surface: S).select { |r| r[:kind] == "PersonalMemoryCandidate" }
      .map { |r| r[:row_id] }
  end

  def promote(rt, cand_ref)
    receipt = rt.verify_candidate!(candidate_ref: cand_ref, surface: S)
    asked = rt.acceptance_question(candidate_ref: cand_ref,
                                   verification_receipt_ref: receipt["receipt_id"], surface: S)
    rt.accept_candidate!(candidate_ref: cand_ref,
                         verification_receipt_ref: receipt["receipt_id"],
                         consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                                    "question" => asked["question"], "answer" => "好" },
                         surface: S)
  end

  def recall(rt, intent, now: nil, **over)
    args = { request: BASE.merge("intent" => intent).merge(over), surface: S }
    args[:now] = now unless now.nil?
    rt.recall(**args)
  end

  # --- 最重要的一條：不得退化成「回傳全部」 -----------------------------

  def test_an_unrelated_intent_selects_nothing_and_says_why
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n要支援一邊寫一邊讀。\n")
      pack = recall(rt, "quantum knitting 完全不相關")

      assert_empty pack["selected_memories"], "不相關的 intent 不得回傳任何東西"
      # **而且要說明為什麼**——靜默的空結果與「真的沒有」分不出來。
      reasons = pack["omitted_or_gap_notice"].map { |n| n["reason"] }
      assert_includes reasons, OMOS::Recall::NOT_APPLICABLE_FILTERED
      assert_equal 1, pack["not_applicable_filtered_count"]
    end
  end

  def test_a_related_intent_selects_the_matching_memory
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份要帶走 -wal 與 -shm。\n")
      pack = recall(rt, "WAL 備份")
      assert_equal 1, pack["selected_memories"].size
      assert_includes pack["selected_memories"].first["content"], "WAL"
    end
  end

  def test_only_the_relevant_one_of_several_is_selected
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份要帶走 -wal 與 -shm。\n")
      seed(rt, path, dir, "cake.md", "# 蛋糕配方\n\n糖與麵粉的比例。\n")
      pack = recall(rt, "WAL 備份")

      assert_equal 1, pack["selected_memories"].size, "兩筆裡只有一筆相關"
      assert_equal 1, pack["not_applicable_filtered_count"]
    end
  end

  # --- 權限決定在候選集之前，而且覆蓋每一筆被選中的 ---------------------

  def test_the_permission_decision_covers_every_selected_memory
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份注意事項。\n")
      pack = recall(rt, "WAL")

      assert_equal true, pack["permission_decision_before_selection"]
      selected = pack["selected_memories"].map { |m| m["memory_ref"] }
      covered = pack["permission_decision_covered_memory_refs"]
      assert_empty selected - covered, "被選中的每一筆都必須在權限決定的範圍內"
      # 每一筆都要有 intersection 條目，否則跨 owner 無從檢查
      inter = pack["permission_intersection_refs"].map { |e| e["memory_ref"] }
      assert_empty selected - inter
    end
  end

  def test_another_persons_memory_is_outside_the_permission_decision
    with_store do |rt, path, dir|
      mine = seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份注意事項。\n").first
      # 另一個人的同主題內容
      src = File.join(dir, "theirs.md")
      File.write(src, "# 也在講 WAL\n\n別人的筆記。\n")
      OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                        owner_ref: "urn:omos:employee:someone-else",
                                        tenant_id: TENANT, surface: S)

      pack = recall(rt, "WAL")
      refs = pack["selected_memories"].map { |m| m["memory_ref"] }
      assert_equal [mine], refs, "別人的記憶不得進入我的召回結果"
      assert_equal 1, pack["permission_decision_covered_memory_refs"].size
    end
  end

  def test_the_pack_carries_every_field_the_contract_requires
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份注意事項。\n")
      pack = recall(rt, "WAL")
      missing = OMOS::Contract.recall_pack_required_fields - pack.keys
      assert_empty missing, "契約的 13 個必填欄位缺了：#{missing.inspect}"
    end
  end

  # --- 提案與記憶必須分得出來 -------------------------------------------

  def test_a_proposal_is_labelled_as_not_yet_verified
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份注意事項。\n")
      entry = recall(rt, "WAL")["selected_memories"].first

      assert_equal "PersonalMemoryCandidate", entry["kind"]
      assert_includes entry["standing"], "尚未驗證"
      refute_nil entry["freshness"], "沒有 freshness 等於無從判斷新舊（契約禁止）"
      assert_equal "CREATED_AT", entry["freshness_basis"]
    end
  end

  def test_a_promoted_memory_is_labelled_as_verified_and_agreed
    with_store do |rt, path, dir|
      cand = seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份注意事項。\n").first
      promote(rt, cand)
      entry = recall(rt, "WAL")["selected_memories"].first

      assert_equal "PersonalMemoryRecord", entry["kind"]
      assert_includes entry["standing"], "已查核並經你同意"
      assert_equal "LAST_VERIFIED", entry["freshness_basis"]
      refute_nil entry["verification_receipt_ref"]
      refute_nil entry["personal_acceptance_ref"]
    end
  end

  # 升格之後，同一件事不得以提案的身分再出現一次。
  def test_a_promoted_candidate_is_not_returned_alongside_its_record
    with_store do |rt, path, dir|
      cand = seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份注意事項。\n").first
      promote(rt, cand)
      pack = recall(rt, "WAL")

      kinds = pack["selected_memories"].map { |m| m["kind"] }
      assert_equal ["PersonalMemoryRecord"], kinds,
                   "同一件事不得同時以記憶與提案的身分出現"
    end
  end

  # --- 三態都要說對（review NO_GO P1-2 要求補的）------------------------
  #
  # 上一版對所有 Candidate 固定印 PROPOSED 文案與列上建立當時的 governance，
  # 所以 VERIFIED／VERIFICATION_FAILED／DECLINED 三態全部說錯。

  def test_a_verified_candidate_is_not_still_reported_as_unverified
    with_store do |rt, path, dir|
      cand = seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n").first
      rt.verify_candidate!(candidate_ref: cand, surface: S)
      entry = recall(rt, "WAL")["selected_memories"].first

      assert_equal OMOS::EffectiveState::VERIFIED, entry["effective_state"]
      assert_equal "PASS", entry["verification_status"],
                   "查核過了就不能再印列上的 NOT_RUN"
      refute_nil entry["verification_receipt_ref"]
      assert_includes entry["standing"], "查核通過"
      assert_equal "LAST_VERIFIED", entry["freshness_basis"]
    end
  end

  def test_a_failed_verification_is_reported_as_failed
    with_store do |rt, path, dir|
      cand = seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n").first
      FileUtils.rm_rf(OMOS::EvidenceSnapshot.root(path))
      rt.verify_candidate!(candidate_ref: cand, surface: S)
      entry = recall(rt, "WAL")["selected_memories"].first

      assert_equal OMOS::EffectiveState::VERIFICATION_FAILED, entry["effective_state"]
      assert_equal "FAIL", entry["verification_status"]
      assert_includes entry["standing"], "查核沒通過"
    end
  end

  def test_a_declined_candidate_is_reported_as_declined_but_still_a_proposal
    with_store do |rt, path, dir|
      cand = seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n").first
      receipt = rt.verify_candidate!(candidate_ref: cand, surface: S)
      asked = rt.acceptance_question(candidate_ref: cand,
                                     verification_receipt_ref: receipt["receipt_id"], surface: S)
      rt.accept_candidate!(candidate_ref: cand,
                           verification_receipt_ref: receipt["receipt_id"],
                           consent: { "decision" => "DECLINED", "decided_by" => "USER",
                                      "question" => asked["question"], "answer" => "不要" },
                           surface: S)
      entry = recall(rt, "WAL")["selected_memories"].first

      assert_equal OMOS::EffectiveState::DECLINED, entry["effective_state"]
      assert_equal "DECLINED", entry["acceptance_status"]
      assert_includes entry["standing"], "仍保留為提案"
      # 拒絕過的仍然召得回來——Owner 明定它還是提案，不是消失。
      refute_nil entry["content"]
    end
  end

  # --- scope 三欄真的承重（review NO_GO P1-3）---------------------------

  def test_an_unsupported_scope_is_refused_rather_than_silently_empty
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n")
      [{ "requester_scope" => "NO_ACCESS" },
       { "ownership_mode" => "NOT_THE_ROW_MODE" },
       { "visibility_scope" => "NO_ACCESS" }].each do |bad|
        err = assert_raises(OMOS::Runtime::Rejected, "#{bad.keys.first} 亂值應被拒") do
          recall(rt, "WAL", **bad)
        end
        assert_includes err.message, OMOS::Runtime::RECALL_REQUEST_INVALID
      end
    end
  end

  # 支援的模式，但列上的 governance 不相符 → 不得進入權限範圍。
  def test_a_row_whose_governance_does_not_match_is_outside_the_coverage
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n")
      pack = recall(rt, "WAL")
      assert_equal 1, pack["permission_decision_covered_memory_refs"].size

      # 把請求宣稱的 visibility 換成另一個**契約認識但與列不符**的值，
      # 列就不該被涵蓋。這裡用 request 層擋掉（不支援），所以改以直接
      # 檢查 owned_by? 的判準有沒有把 governance 納入。
      tuple = { "employee_owner_ref" => OWNER, "tenant_id" => TENANT,
                "ownership_mode" => "EMPLOYEE_CONTROLLED",
                "visibility_scope" => "SOMETHING_ELSE" }
      row = rt.read_rows(surface: S).find { |r| r[:kind] == "PersonalMemoryCandidate" }
      refute OMOS::Recall.owned_by?(row[:resource], tuple),
             "列上的 governance 與宣稱的 visibility 不符時不得納入權限範圍"
    end
  end

  # --- budget 的天花板由產品定（review NO_GO P1-4）----------------------

  def test_a_budget_above_the_product_ceiling_is_refused
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n")
      err = assert_raises(OMOS::Runtime::Rejected) do
        recall(rt, "WAL", "context_budget" => OMOS::Recall::MAX_CONTEXT_BUDGET + 1)
      end
      assert_includes err.message, OMOS::Runtime::RECALL_REQUEST_INVALID
    end
  end

  # intent 命中 memory_kind 不得等於命中全部（上一版的災難路徑）。
  def test_an_intent_matching_the_memory_kind_does_not_return_every_row_of_that_kind
    with_store do |rt, path, dir|
      seed(rt, path, dir, "a.md", "# 改用 WAL\n\n備份。\n")
      seed(rt, path, dir, "b.md", "# 蛋糕配方\n\n糖與麵粉。\n")
      pack = recall(rt, "DECISION")

      assert_empty pack["selected_memories"],
                   "intent 命中 memory_kind 不得把同類全部撈出來"
    end
  end

  # --- 零結果也要有 gap notice（卡片 A6）--------------------------------

  def test_an_empty_store_still_produces_a_gap_notice
    with_store do |rt, _path, _dir|
      pack = recall(rt, "任何事")
      assert_empty pack["selected_memories"]
      refute_empty pack["omitted_or_gap_notice"],
                   "靜默的空結果與「真的查過但沒有」分不出來"
    end
  end

  # --- budget --------------------------------------------------------

  def test_a_tight_budget_omits_rather_than_truncates_and_says_so
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n#{"長" * 300}\n")
      pack = recall(rt, "WAL", "context_budget" => 20)

      assert_empty pack["selected_memories"]
      assert_includes pack["omitted_or_gap_notice"].map { |n| n["reason"] },
                      OMOS::Recall::BUDGET_OMITTED
      assert_equal 1, pack["budget_usage"]["omitted_for_budget"]
      # **不得截斷內容**——截斷會讓使用者讀到半句話卻以為是全部。
      assert_operator pack["budget_usage"]["used"], :<=, 20
    end
  end

  # --- pack 的完整大小有硬上限（review 第 2 輪 P1）----------------------
  #
  # 上一版只累計**內容字元數**，而 pack 會在六個陣列裡重複展開每一筆的 ref
  # 與 metadata。實測 600 筆兩字內容：報 used 7090/20000，實際 JSON 700 KB；
  # reviewer 用 5000 筆得到 5.3 MB。報表說只用三分之一、實際已經爆量。
  #
  # 這幾條都走**正式 `Runtime#recall`**，不是直接呼叫 `Recall.build_pack`。

  def test_many_tiny_memories_cannot_produce_an_oversized_pack
    with_store do |rt, path, dir|
      300.times do |i|
        src = File.join(dir, "n#{i}.md")
        File.write(src, "# 知識 #{i}\n\n知識\n")
        OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                          owner_ref: OWNER, tenant_id: TENANT, surface: S)
      end

      pack = recall(rt, "知識", "context_budget" => OMOS::Recall::MAX_CONTEXT_BUDGET)
      bytes = JSON.generate(pack).bytesize

      assert_operator bytes, :<=, OMOS::Recall::MAX_PACK_BYTES,
                      "pack 完整序列化後 #{bytes} bytes，超過產品上限"
      assert_operator pack["selected_memories"].size, :<=, OMOS::Recall::MAX_SELECTED_MEMORIES
      # 被擋下來的要說出來，不是靜默消失。
      assert_includes pack["omitted_or_gap_notice"].map { |n| n["reason"] },
                      OMOS::Recall::BUDGET_OMITTED
    end
  end

  # 覆蓋清單本身也要有界——5000 個 ref 就 350KB，一筆都沒選中也會爆。
  def test_the_covered_ref_list_is_bounded_but_still_covers_every_selected
    with_store do |rt, path, dir|
      120.times do |i|
        src = File.join(dir, "n#{i}.md")
        File.write(src, "# 知識 #{i}\n\n知識\n")
        OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                          owner_ref: OWNER, tenant_id: TENANT, surface: S)
      end
      pack = recall(rt, "知識")

      emitted = pack["permission_decision_covered_memory_refs"]
      assert_operator emitted.size, :<=, OMOS::Recall::MAX_COVERED_REFS_EMITTED
      assert_equal 120, pack["permission_decision_covered_count"],
                   "真正的總數要說出來，不能只給截斷後的清單"
      assert_equal true, pack["permission_decision_covered_truncated"]

      # **不變式仍然要可檢查**：被選中的每一筆都必須在列出的覆蓋清單裡。
      selected = pack["selected_memories"].map { |m| m["memory_ref"] }
      assert_empty selected - emitted,
                   "截斷覆蓋清單時必須優先保留全部被選中的 ref"
    end
  end

  def test_the_budget_report_states_all_three_ceilings
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n")
      usage = recall(rt, "WAL")["budget_usage"]

      assert_equal OMOS::Recall::MAX_SELECTED_MEMORIES, usage["selected_limit"]
      assert_equal OMOS::Recall::MAX_PACK_BYTES, usage["pack_byte_limit"]
      refute_nil usage["limit"]
      # 呼叫端要能知道自己被擋在哪一道，否則「只用了三分之一」那種誤導會再發生。
      refute_nil usage["selected_count"]
    end
  end

  # --- review 第 3 輪 Q4 指出的三個可能假綠，逐一補反證 -----------------

  # ① 覆蓋清單測試原本沒要求「填滿到 min(total, 50)」，所以退化成
  #    「只輸出被選中的 ref」仍然會綠。
  def test_the_covered_list_is_filled_up_to_the_limit_not_just_the_selected
    with_store do |rt, path, dir|
      120.times do |i|
        src = File.join(dir, "n#{i}.md")
        File.write(src, "# 知識 #{i}\n\n知識\n")
        OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                          owner_ref: OWNER, tenant_id: TENANT, surface: S)
      end
      pack = recall(rt, "知識")
      emitted = pack["permission_decision_covered_memory_refs"]
      selected = pack["selected_memories"].map { |m| m["memory_ref"] }

      assert_equal [120, OMOS::Recall::MAX_COVERED_REFS_EMITTED].min, emitted.size,
                   "覆蓋清單必須填滿到 min(總數, 上限)，否則退化成只列被選中的也會過"
      assert_operator emitted.size, :>, selected.size,
                      "填滿之後必然多於被選中的筆數"
    end
  end

  # ② budget 報告測試原本沒驗 covered_ref_limit。
  def test_the_budget_report_states_all_four_ceilings_and_the_actual_bytes
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n")
      usage = recall(rt, "WAL")["budget_usage"]

      assert_equal OMOS::Recall::MAX_SELECTED_MEMORIES, usage["selected_limit"]
      assert_equal OMOS::Recall::MAX_PACK_BYTES, usage["pack_byte_limit"]
      assert_equal OMOS::Recall::MAX_COVERED_REFS_EMITTED, usage["covered_ref_limit"]
      refute_nil usage["limit"]
      refute_nil usage["pack_bytes"], "實際位元組要報出來，不然上限無從對照"
      # 分原因計數：三個 key 都要存在，否則「原因分開講」是空話。
      assert_equal %w[context_budget pack_bytes selected_limit],
                   usage["omitted_by_reason"].keys.sort
    end
  end

  # ③ stale notice 必須在 byte trimming **之後**依最終 selected 判定。
  #
  # review 第 4 輪 P2：我上一版這條測試裡**一筆 stale 都沒有**（Inbox 造的
  # Candidate 沒有 review_due_at，所以 stale? 永遠 false），於是舊的
  # 「裁切前算 stale」放回去也會通過——那條測試證明不了它宣稱的事。
  #
  # 現在照 reviewer 指定的四個條件安排：真的有一筆 stale、它排在尾端、
  # 裁切確實移除它、最終沒有 stale 也沒有 STALE_PRESENT。
  def test_the_stale_notice_is_recomputed_after_byte_trimming
    with_store do |rt, path, dir|
      intent = "知識 備份"
      # 要 19 筆才湊得到 64 KB：Inbox 的 EXCERPT_LIMIT=800 會把每筆內容截到
      # 八百字（約 2.4 KB），所以少數幾筆根本觸發不了位元組裁切——我上一版
      # 只放 3 筆，前置條件因此直接失敗，等於那條測試從頭就測不到東西。
      19.times do |i|
        src = File.join(dir, "head#{i}.md")
        File.write(src, "# 知識 #{i}\n\n知識 備份 #{"知識備份" * 400}\n")
        OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                          owner_ref: OWNER, tenant_id: TENANT, surface: S)
      end
      # 只命中「知識」的排後面，並讓它成為唯一的 stale。
      tail_src = File.join(dir, "tail.md")
      File.write(tail_src, "# 知識\n\n#{"知識" * 400}\n")
      OMOS::Inbox.import(rt, path, tail_src, memory_kind: "DECISION",
                                             owner_ref: OWNER, tenant_id: TENANT, surface: S)
      tail_ref = rt.read_rows(surface: S)
                   .select { |r| r[:kind] == "PersonalMemoryCandidate" }
                   .find { |r| !r[:resource].dig("content", "statement_or_structured_content")
                                            .include?("備份") }[:row_id]
      refute_nil tail_ref
      stale_ref = promote!(rt, tail_ref)

      pack = recall(rt, intent, now: LATER,
                    "context_budget" => OMOS::Recall::MAX_CONTEXT_BUDGET)

      reasons = pack["budget_usage"]["omitted_by_reason"]
      assert_operator reasons["pack_bytes"], :>, 0,
                      "① 必須真的觸發位元組裁切"
      refute_includes pack["selected_memories"].map { |m| m["memory_ref"] }, stale_ref,
                      "② 那筆 stale 必須正好是被裁掉的"

      # review 第 5 輪 P2：上一版只驗「有裁切」與「stale 不在 selected 裡」，
      # 所以若那筆 stale 其實是被**相關度過濾**掉的（score 0），這條仍然
      # 8 assertions 全綠——它就測不到「裁切之後重算」這件事。
      # reviewer 用變異實際重現了，我也重現了。
      #
      # 把其他三條退出路徑全部鎖成 0，stale 離開 selected 的原因就只剩裁切。
      assert_equal 0, pack["not_applicable_filtered_count"],
                   "③ 不得有任何筆被當成不相關過濾——否則 stale 可能是這樣消失的"
      assert_equal 0, reasons["context_budget"],
                   "③ 不得有任何筆因字元上限被擋"
      assert_equal 0, reasons["selected_limit"],
                   "③ 不得有任何筆因筆數上限被擋"
      assert_equal 0, pack["selected_memories"].count { |m| m["stale"] },
                   "③ 最終 selected 不該還有 stale"
      refute_includes pack["omitted_or_gap_notice"].map { |n| n["reason"] },
                      OMOS::Recall::STALE_PRESENT,
                      "④ 裁掉唯一的 stale 之後不得仍宣稱有 stale"
    end
  end

  # 反向：stale 那筆**留在** selected 裡時 notice 必須出現。
  # 少了這條，「永遠不報 stale」也會讓上面那條綠。
  def test_a_stale_memory_that_survives_trimming_does_produce_the_notice
    with_store do |rt, path, dir|
      cand = seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n").first
      promote!(rt, cand)

      pack = recall(rt, "WAL", now: LATER)
      assert_equal 1, pack["selected_memories"].count { |m| m["stale"] },
                   "前置條件：那筆 stale 必須留在 selected 裡"
      assert_includes pack["omitted_or_gap_notice"].map { |n| n["reason"] },
                      OMOS::Recall::STALE_PRESENT
    end
  end

  # 把一筆 candidate 升格成 Record，回傳它的 record_id。
  #
  # **stale 不是靠改列造出來的。** 只有 Record 帶 governance.review_due_at，
  # materializer 一律填成下一個週期的 anchor（未來）；而 store 用 trigger
  # 擋住就地改列（`in_place_record_overwrite`，我試過，直接 ConstraintException）。
  # 所以「複查期限已過」只能**把時鐘往前推**——那也是真實世界產生它的方式。
  #
  # Candidate 沒有那個欄位，所以不論時鐘推到哪裡都不會 stale。這個差異正好
  # 讓「只有一筆 stale」可以被安排出來。
  def promote!(rt, candidate_ref)
    receipt = rt.verify_candidate!(candidate_ref: candidate_ref, surface: S)
    asked = rt.acceptance_question(candidate_ref: candidate_ref,
                                   verification_receipt_ref: receipt["receipt_id"], surface: S)
    rt.accept_candidate!(
      candidate_ref: candidate_ref, verification_receipt_ref: receipt["receipt_id"],
      consent: { "decision" => "ACCEPTED", "decided_by" => "USER",
                 "question" => asked["question"], "answer" => "好" }, surface: S
    )[:record]["record_id"]
  end

  # 一年後——所有 Record 的複查期限都過了，Candidate 仍然不會 stale。
  LATER = Time.utc(2027, 10, 6)

  # --- pack_bytes 必須等於最終 JSON 大小（review 第 4 輪 P1）-------------

  def test_the_reported_pack_bytes_equals_the_real_serialized_size
    with_store do |rt, path, dir|
      # 大小要跨過四位數邊界：`"null"` 剛好四字元，與四位數同寬，所以用
      # 兩千多 bytes 的 pack 去驗**看不出差異**——我第一版就是這樣漏掉的。
      12.times do |i|
        src = File.join(dir, "m#{i}.md")
        File.write(src, "# 知識 #{i}\n\n#{"知識" * 900}\n")
        OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                          owner_ref: OWNER, tenant_id: TENANT, surface: S)
      end
      pack = recall(rt, "知識", "context_budget" => OMOS::Recall::MAX_CONTEXT_BUDGET)
      actual = JSON.generate(pack).bytesize

      assert_operator actual, :>=, 10_000,
                      "前置條件：pack 必須超過四位數，否則這條測不出差異"
      assert_equal actual, pack.dig("budget_usage", "pack_bytes"),
                   "回報的大小必須等於最終 JSON 的實際大小"
      assert_operator actual, :<=, OMOS::Recall::MAX_PACK_BYTES
    end
  end

  # 兩條不變式用幾種形狀各驗一次。
  def test_every_pack_reports_its_own_true_size_and_stays_under_the_limit
    with_store do |rt, path, dir|
      [1, 5, 25].each do |n|
        n.times do |i|
          src = File.join(dir, "x#{n}-#{i}.md")
          File.write(src, "# 知識 #{n}-#{i}\n\n#{"知識" * 300}\n")
          OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                            owner_ref: OWNER, tenant_id: TENANT, surface: S)
        end
        pack = recall(rt, "知識", "context_budget" => OMOS::Recall::MAX_CONTEXT_BUDGET)
        actual = JSON.generate(pack).bytesize
        assert_equal actual, pack.dig("budget_usage", "pack_bytes"), "n=#{n}"
        assert_operator actual, :<=, OMOS::Recall::MAX_PACK_BYTES, "n=#{n}"
      end
    end
  end

  # 筆數上限擋下的，不得被寫成「超出你給的 context_budget」。
  def test_the_count_limit_is_not_reported_as_a_context_budget_problem
    with_store do |rt, path, dir|
      40.times do |i|
        src = File.join(dir, "n#{i}.md")
        File.write(src, "# 知識 #{i}\n\n知識\n")
        OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                          owner_ref: OWNER, tenant_id: TENANT, surface: S)
      end
      pack = recall(rt, "知識", "context_budget" => OMOS::Recall::MAX_CONTEXT_BUDGET)
      reasons = pack["budget_usage"]["omitted_by_reason"]

      assert_operator reasons["selected_limit"], :>, 0, "這個案例必須觸發筆數上限"
      assert_equal 0, reasons["context_budget"],
                   "字元數明明夠，不得算成 context_budget 的問題"
      details = pack["omitted_or_gap_notice"].map { |n| n["detail"] }.join(" ")
      assert_includes details, "筆數上限"
      refute_includes details, "超出你給的 context_budget"
    end
  end

  # Q2：覆蓋清單截斷後，decision ref 無法只從 pack 重算——pack 要說出這件事。
  def test_the_pack_states_whether_the_decision_ref_can_be_recomputed_from_it
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n")
      small = recall(rt, "WAL")
      assert_equal true, small["permission_decision_ref_recomputable_from_pack"],
                   "沒截斷時 pack 裡有完整的 covered 集合"

      120.times do |i|
        src = File.join(dir, "n#{i}.md")
        File.write(src, "# 知識 #{i}\n\n知識\n")
        OMOS::Inbox.import(rt, path, src, memory_kind: "DECISION",
                                          owner_ref: OWNER, tenant_id: TENANT, surface: S)
      end
      big = recall(rt, "知識")
      assert_equal true, big["permission_decision_covered_truncated"]
      assert_equal false, big["permission_decision_ref_recomputable_from_pack"],
                   "截斷之後就不能再宣稱「內容位址可從 pack 重算驗證」"
    end
  end

  # --- 請求的完整性 ---------------------------------------------------

  def test_a_request_without_an_intent_is_refused
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n")
      err = assert_raises(OMOS::Runtime::Rejected) { recall(rt, "   ") }
      assert_includes err.message, OMOS::Runtime::RECALL_REQUEST_INVALID
    end
  end

  def test_a_request_missing_a_contract_field_is_refused
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n")
      OMOS::Recall::REQUEST_FIELDS.each do |field|
        broken = BASE.merge("intent" => "WAL").reject { |k, _| k == field }
        err = assert_raises(OMOS::Runtime::Rejected, "缺 #{field} 應被拒") do
          rt.recall(request: broken, surface: S)
        end
        assert_includes err.message, OMOS::Runtime::RECALL_REQUEST_INVALID
      end
    end
  end

  # --- 召回留下讀取痕跡（不是繞過既有的授權路徑）-----------------------

  def test_recall_goes_through_the_journalled_read_path
    with_store do |rt, path, dir|
      seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n")
      before = rt.operation_log.fetch("operations").count { |o| o["kind"] == "STORE_READ" }
      recall(rt, "WAL")
      after = rt.operation_log.fetch("operations").count { |o| o["kind"] == "STORE_READ" }
      assert_operator after, :>, before, "召回必須走既有的 read_rows，留下 STORE_READ"
    end
  end

  # --- effective state 是單一來源 -------------------------------------

  def test_effective_state_is_the_only_place_that_reverse_looks_up_promotion
    %w[review_queue.rb recall.rb inbox.rb].each do |file|
      # **只看程式碼，不看註解**——這幾個檔的註解會解釋為什麼反查搬走了，
      # 整檔比對會被自己的說明文字誤判。
      code = File.read(File.expand_path("../lib/omos/#{file}", __dir__))
                 .lines.reject { |l| l.strip.start_with?("#") }.join
      hits = code.scan(/origin_candidate_ref/).size
      assert_equal 0, hits,
                   "#{file} 有 #{hits} 處自己反查升格狀態——那是 EffectiveState 的工作"
    end

    # 反面：投影自己必須真的在做那件事，否則上面那條變成空話。
    projection = File.read(File.expand_path("../lib/omos/effective_state.rb", __dir__))
    assert_match(/origin_candidate_ref/, projection)
  end

  def test_declining_keeps_it_a_proposal_in_the_effective_state
    with_store do |rt, path, dir|
      cand = seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n").first
      receipt = rt.verify_candidate!(candidate_ref: cand, surface: S)
      asked = rt.acceptance_question(candidate_ref: cand,
                                     verification_receipt_ref: receipt["receipt_id"], surface: S)
      rt.accept_candidate!(candidate_ref: cand,
                           verification_receipt_ref: receipt["receipt_id"],
                           consent: { "decision" => "DECLINED", "decided_by" => "USER",
                                      "question" => asked["question"], "answer" => "不要" },
                           surface: S)

      idx = OMOS::EffectiveState.index(rt.read_rows(surface: S))
      state = OMOS::EffectiveState.for_candidate(cand, idx)
      assert_equal OMOS::EffectiveState::DECLINED, state["state"]
      assert_equal true, state["still_a_proposal"], "拒絕不是終局，仍保留為提案"
    end
  end

  def test_the_inbox_shows_the_current_state_not_the_creation_time_value
    with_store do |rt, path, dir|
      cand = seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n").first
      promote(rt, cand)
      entry = OMOS::Inbox.entries(rt, path, surface: S).first

      assert_equal "PROMOTED", entry["effective_state"]
      # 列上的原值仍然保留——那是建立當時的事實，不該被改寫。
      assert_equal "PROPOSED", entry["candidate_status"]
    end
  end

  def test_the_test_clock_puts_the_seed_before_the_review_anchor
    anchor = Time.parse(OMOS::ReviewQueue.period_for(REVIEW_AT)[:scheduled_anchor_at])
    assert_operator SEED_AT, :<=, anchor
    assert_operator anchor, :<=, REVIEW_AT
  end

  def test_a_promoted_candidate_drops_out_of_the_weekly_queue
    with_store do |rt, path, dir|
      cand = seed(rt, path, dir, "wal.md", "# 改用 WAL\n\n備份。\n", at: SEED_AT).first
      due = OMOS::ReviewQueue.due(rt, now: REVIEW_AT, surface: S)[:items]
      assert(due.any? { |i| i["candidate_id"] == cand })

      promote(rt, cand)
      after = OMOS::ReviewQueue.due(rt, now: REVIEW_AT, surface: S)[:items]
      refute(after.any? { |i| i["candidate_id"] == cand })
    end
  end
end
