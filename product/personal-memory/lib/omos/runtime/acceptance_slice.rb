# frozen_string_literal: true
#
# Runtime 的「確認＋升格」切片（原 runtime.rb 524–787 行，逐字搬移、僅縮排 +2）。
#
# **這是搬位置，不是重新設計**（重構卡 CARD-PERSONAL-RUNTIME-REFACTOR-20261005）。
# 行為完全不變：方法仍從 `OMOS::Runtime` 叫得到，常數仍可寫 `Runtime::X`。
#
# 巢狀在 `class Runtime` 裡面，是為了讓裡面不加前綴的常數（`Rejected`、
# `RECORD_KIND`、`SURFACES`…）照原詞法範圍解析；頂層 module 會 NameError，
# 而且只在執行到那一行才爆。

module OMOS
  class Runtime
    module AcceptanceSlice
      # --- 你確認 ＋ 轉換（A6 ＋ A4，Owner 裁決 2026-10-05「選 A」）---------

      # 常數留在 runtime.rb（Runtime 本體），不放在切片裡——見 runtime.rb 的說明。

      def reject_caller_issued_acceptance!
        raise Rejected.new(ACCEPTANCE_CALLER_ISSUED,
                           "AcceptanceReceipt 只能由 Runtime 的確認路徑發行；" \
                           "issued_by 不得由呼叫端提供")
      end

      # 要問使用者的那句話。**AI 先查核、展示內容，才問**（Owner 的 S9 順序）。
      #
      # 這支會先解析查核憑證：查核沒 PASS 就連問都不該問，否則等於請使用者
      # 為一個還沒查核過的東西背書。
      def acceptance_question(candidate_ref:, verification_receipt_ref:, surface:, binding: nil)
        rows = read_rows(surface: surface, binding: binding)
        candidate = candidate_row!(rows, candidate_ref)[:resource]
        receipt = verification_row!(rows, verification_receipt_ref, candidate)

        unless receipt["verification_status"] == "PASS"
          raise Rejected.new("PMR_VERIFICATION_NOT_PASSED",
                             "查核結果是 #{receipt["verification_status"]}，不得請使用者確認升格")
        end

        question = Acceptance.question_for(candidate)

        # review NO_GO P1-2：上一版沒有留下任何「問過了」的痕跡，所以呼叫端
        # 可以自己組一個含 candidate ref 的 question 直接 accept，完全跳過
        # 「查核 → 展示 → 逐筆問」。現在把正式問句記進 operation journal，
        # `accept_candidate!` 必須對得上它。
        #
        # **這只堵住跳步，不證明是真人回答的。** 留痕的是同一個 runtime，
        # 模型可以先 request 再自己答。它證明的是「正式問句被送出去了」，
        # 不是「有人回答了」——契約的 `request_is_not_proof_of_a_human_rule`
        # 把這件事寫明，不假裝。
        journal(surface, ACCEPTANCE_REQUESTED, Contract.requested_path, binding,
                { "subject_candidate_ref" => candidate["candidate_id"],
                  "verification_receipt_ref" => receipt["receipt_id"],
                  "question" => question })

        { "question" => question,
          "candidate_ref" => candidate["candidate_id"],
          "verification_receipt_ref" => receipt["receipt_id"],
          # 展示給使用者看的內容本身——「展示要採納的內容」那一步。
          "content" => candidate.dig("content", "statement_or_structured_content"),
          "memory_kind" => candidate["memory_kind"],
          "checks" => receipt["checks"] }
      end

      # 這一筆的正式問句有沒有被送出去過，而且與現在要記的答覆對得上。
      private def acceptance_request!(candidate:, verification:, question:)
        # `operation_log` 回的是 `{"store" =>, "operations" =>}`，不是陣列。
        asked = operation_log.fetch("operations", [])
                             .select { |op| op["kind"] == ACCEPTANCE_REQUESTED }
                             .filter_map { |op| op["request"] }
        hit = asked.find do |r|
          r["subject_candidate_ref"] == candidate["candidate_id"] &&
            r["verification_receipt_ref"] == verification["receipt_id"] &&
            r["question"] == question
        end
        return hit unless hit.nil?

        raise Rejected.new(ACCEPTANCE_WITHOUT_REQUEST,
                           "沒有這一筆的 ACCEPTANCE_REQUESTED 紀錄，或問句與當時送出的不是同一句；" \
                           "必須先經過「查核 → 展示 → 逐筆問」")
      end

      # 使用者答覆之後。**明確同意才升格。**
      #
      # 回傳 `{ acceptance:, record: }`；拒絕或未同意時 `record` 是 nil，
      # 而 candidate 原封不動留在 store 裡當提案——Owner 的
      # 「沒回答或拒絕，就保留為提案」在這裡是結構性的：
      # 沒有任何一條路徑會在 decision != ACCEPTED 時產生 Record。
      def accept_candidate!(candidate_ref:, verification_receipt_ref:, consent:,
                            surface:, binding: nil)
        authorize!(surface, binding)
        rows = read_rows(surface: surface, binding: binding)
        candidate = candidate_row!(rows, candidate_ref)[:resource]
        receipt = verification_row!(rows, verification_receipt_ref, candidate)

        problem = Acceptance.problem(consent, candidate: candidate)
        raise Rejected.new(ACCEPTANCE_NOT_GIVEN, problem) unless problem.nil?

        # 必須對得上先前送出的正式問句（P1-2）。
        acceptance_request!(candidate: candidate, verification: receipt,
                            question: consent["question"])

        acceptance_ref = EvidenceSnapshot.acceptance_receipt_ref(
          EvidenceSnapshot.digest_of(JSON.generate(
            [candidate["candidate_id"], receipt["receipt_id"],
             consent["decision"], consent["answer"]]
          ))
        )
        # 與 P1-4a 同一個理由：同樣的答覆就是同一張確認紀錄，
        # `issued_at` 保留第一次的。
        prior = rows.find { |r| r[:row_id] == acceptance_ref && r[:kind] == Acceptance::KIND }
        unless prior.nil?
          existing_record = rows.find do |r|
            r[:kind] == RECORD_KIND && r[:resource]["origin_candidate_ref"] == candidate["candidate_id"]
          end
          return { acceptance: prior[:resource], record: existing_record&.fetch(:resource) }
        end

        acceptance = {
          "acceptance_ref" => acceptance_ref,
          "tenant_id" => candidate["tenant_id"],
          "employee_owner_ref" => candidate["employee_owner_ref"],
          "subject_candidate_ref" => candidate["candidate_id"],
          "verification_receipt_ref" => receipt["receipt_id"],
          "question" => consent["question"],
          "answer" => consent["answer"],
          "decided_by" => Acceptance::DECIDED_BY,
          "decision" => consent["decision"],
          "issued_by" => SURFACES.fetch(surface, surface.to_s),
          "issued_at" => now
        }

        self_check = Acceptance.receipt_problem(acceptance, candidate: candidate,
                                                            verification_receipt: receipt)
        raise Rejected.new("PMR_ACCEPTANCE_RECEIPT_SELF_INCONSISTENT", self_check) unless self_check.nil?

        prepared = [prepare_row!(kind: Acceptance::KIND, resource: acceptance,
                                 idempotency_key: "accept:#{acceptance["acceptance_ref"]}")]

        # **拒絕也留痕，但不升格。** 留痕是因為「問過了、被拒了」本身是事實；
        # 不升格是因為 decision 不是 ACCEPTED。
        unless Acceptance.accepted?(consent)
          commit_prepared!(prepared, surface: surface, binding: binding)
          return { acceptance: acceptance, record: nil }
        end

        # review NO_GO P1-4b：確認紀錄、Record 自己的 support links、Record
        # 三者必須一起落地或一起不落地。先全部判定完（在交易之外），再一次 commit。
        record, prepared = prepare_record!(candidate: candidate, verification: receipt,
                                           acceptance: acceptance, rows: rows,
                                           prepared: prepared)
        commit_prepared!(prepared, surface: surface, binding: binding)
        { acceptance: acceptance, record: record }
      end

      private def candidate_row!(rows, ref)
        row = rows.find { |r| r[:row_id] == ref && r[:kind] == Verification::SUBJECT_KIND }
        raise Rejected.new(CANDIDATE_UNKNOWN, ref.to_s) if row.nil?

        row
      end

      private def verification_row!(rows, ref, candidate)
        row = rows.find { |r| r[:row_id] == ref && r[:kind] == Verification::KIND }
        raise Rejected.new("PMR_VERIFICATION_RECEIPT_UNKNOWN", ref.to_s) if row.nil?

        problem = Verification.receipt_problem(row[:resource], candidate: candidate)
        raise Rejected.new("PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT", problem) unless problem.nil?

        row[:resource]
      end

      # 唯一一條建立 Record 的路徑。**private**，而且只有 `accept_candidate!`
      # 呼叫得到；generic write 仍然一律被 `materialize_record` 擋死。
      #
      # Record 要自己的 support link：契約的 `validate_support_refs` 要求
      # link 的 `target_ref` 等於它支撐那一列的 id，所以不能沿用 candidate 的。
      # 新 link 把 evidence／anchor 原樣帶過來——證據沒變，只是多一個被支撐者。
      #
      # 這支**只判定、不落地**（P1-4b）：回傳 record 與整批 prepared，
      # 由呼叫端一次 commit。
      private def prepare_record!(candidate:, verification:, acceptance:, rows:, prepared:)
        digest = EvidenceSnapshot.digest_of(JSON.generate(
          [candidate["candidate_id"], verification["receipt_id"], acceptance["acceptance_ref"]]
        ))
        record_id = EvidenceSnapshot.record_ref(digest)

        links = rows.select { |r| r[:kind] == Verification::LINK_KIND }
                    .map { |r| r[:resource] }
                    .select { |l| l.is_a?(Hash) && l["target_ref"] == candidate["candidate_id"] }

        new_link_refs = links.map do |link|
          copy = link.merge(
            "link_id" => EvidenceSnapshot.link_ref(
              EvidenceSnapshot.digest_of("#{record_id}:#{link["link_id"]}")
            ),
            "target_ref" => record_id
          )
          prepared << prepare_row!(kind: Verification::LINK_KIND, resource: copy,
                                   idempotency_key: "record-link:#{copy["link_id"]}",
                                   pending: prepared)
          copy["link_id"]
        end

        record = build_record(candidate: candidate, verification: verification,
                              acceptance: acceptance, record_id: record_id,
                              support_link_refs: new_link_refs)

        prepared << prepare_row!(kind: RECORD_KIND, resource: record,
                                 idempotency_key: "record:#{record_id}",
                                 pending: prepared)
        [record, prepared]
      end

      # Record 的本體。
      #
      # `candidate_snapshot` 是**materializer 依它解析到的憑證斷言的狀態**，
      # 不是去改 candidate 那一列。append-only 的 store 裡，candidate 列上的
      # `candidate_status` 是建立當時的事實；「現在被接受了」這件事由憑證鏈
      # 表達，snapshot 把那個結論記在 Record 上。
      #
      # governance 的 ownership_mode／visibility_scope **原樣沿用 candidate**。
      # 那兩個值目前用的是 fixture 那一套詞彙（EMPLOYEE_OWNED／EMPLOYEE_PRIVATE）
      # 而不是 ownership_visibility_contract 那一套——那是
      # CARD-VISIBILITY-FIELD-SEMANTICS-CLEANUP 待 Owner 裁決的事，
      # **本卡不順手改**，否則新舊列會用兩套不同的值。
      private def build_record(candidate:, verification:, acceptance:, record_id:,
                               support_link_refs:)
        g = candidate["governance"] || {}
        created = now
        # review_due_at 用產品既有的週期推導，不自己發明 cadence。
        next_period = ReviewQueue.period_for(Time.now.utc + (7 * 24 * 60 * 60))

        { "record_id" => record_id,
          "tenant_id" => candidate["tenant_id"],
          "employee_owner_ref" => candidate["employee_owner_ref"],
          "origin_candidate_ref" => candidate["candidate_id"],
          "memory_kind" => candidate["memory_kind"],
          "content" => candidate["content"],
          "applicability" => candidate["applicability"],
          "validity_interval" => candidate["validity_interval"],
          "support_link_refs" => support_link_refs,
          "provenance" => candidate["provenance"],
          "candidate_snapshot" => {
            "candidate_status" => "ACCEPTED_FOR_RECORD",
            "verification_status" => verification["verification_status"],
            "acceptance_status" => "ACCEPTED"
          },
          "governance" => {
            "ownership_mode" => g["ownership_mode"],
            "visibility_scope" => g["visibility_scope"],
            "sensitivity" => g["sensitivity"],
            "acl_ref" => g["acl_ref"],
            "verification_status" => verification["verification_status"],
            "acceptance_status" => "ACCEPTED",
            "verification_receipt_ref" => verification["receipt_id"],
            "personal_acceptance_ref" => acceptance["acceptance_ref"],
            # freshness 記的是**最後一次查核的時刻**——事實，不是新詞彙。
            "freshness" => verification["issued_at"],
            "review_due_at" => next_period[:scheduled_anchor_at],
            "conflict_refs" => [],
            # 新列沒有前身。必填欄位不能是 nil（通用檢查把 nil 視為缺），
            # 所以用空陣列表達「沒有」，與同組的 conflict_refs 同形。
            "supersedes" => [],
            "superseded_by" => [],
            # 上游 permission-retention-deletion 的五個值之一，新列是 RETAINED。
            "retention_state" => "RETAINED"
          },
          "chronology" => {
            "created_at" => created,
            "effective_from" => candidate.dig("validity_interval", "effective_from") || created
          },
          "record_status" => "ACTIVE" }
      end
    end
  end
end
