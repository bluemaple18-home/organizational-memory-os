# frozen_string_literal: true
#
# Runtime 的「更正」切片（原 runtime.rb 786–1130 行，逐字搬移、僅縮排 +2）。
#
# **這是搬位置，不是重新設計**（重構卡 CARD-PERSONAL-RUNTIME-REFACTOR-20261005 S1）。
# 行為完全不變：方法仍從 `OMOS::Runtime` 叫得到，常數仍可寫 `Runtime::X`。
#
# 巢狀在 `class Runtime` 裡面，是為了讓裡面不加前綴的常數（`Rejected`、
# `RECORD_KIND`、`SURFACES`、`Correction`…）照原本的詞法範圍解析。
# 若改成頂層 module，這些會變成 NameError——而且只在執行到那一行才爆。

module OMOS
  class Runtime
    module CorrectionSlice
      # --- 改掉記錯的（SSP-293 correction_flow）-----------------------------

      CORRECTION_PROPOSAL_INVALID = "PMR_CORRECTION_PROPOSAL_INVALID"
      CORRECTION_PROPOSAL_UNKNOWN = "PMR_CORRECTION_PROPOSAL_UNKNOWN"
      CORRECTION_CALLER_ISSUED = "PMR_SUPERSESSION_RECEIPT_CALLER_ISSUED"
      CORRECTION_NOT_ACCEPTED = "PMR_CORRECTION_NOT_ACCEPTED"
      CORRECTION_TARGET_NOT_EFFECTIVE = "PMR_CORRECTION_TARGET_NOT_EFFECTIVE"

      def reject_caller_issued_supersession!
        raise Rejected.new(CORRECTION_CALLER_ISSUED,
                           "MemorySupersessionReceipt 只能由 Runtime 的更正路徑發行；" \
                           "resulting_record_status 由 correction_kind 依契約映射，" \
                           "不得由呼叫端提供")
      end

      # 第一步：提出更正。**只是提案，什麼都還沒生效。**
      def propose_correction!(target_record_ref:, correction_kind:, evidence_refs:,
                              surface:, binding: nil)
        authorize!(surface, binding)
        rows = read_rows(surface: surface, binding: binding)
        target = rows.find { |r| r[:row_id] == target_record_ref && r[:kind] == RECORD_KIND }
        raise Rejected.new("PMR_CORRECTION_TARGET_UNKNOWN", target_record_ref.to_s) if target.nil?

        # 已經作廢／被取代的那筆不得再被提案更正。
        assert_target_effective!(rows, target_record_ref)

        record = target[:resource]
        created = now
        proposal = {
          "proposal_id" => EvidenceSnapshot.correction_proposal_ref(
            EvidenceSnapshot.digest_of(JSON.generate(
              [target_record_ref, correction_kind, Array(evidence_refs).sort]
            ))
          ),
          "tenant_id" => record["tenant_id"],
          "employee_owner_ref" => record["employee_owner_ref"],
          "target_record_ref" => target_record_ref,
          "correction_kind" => correction_kind,
          "correction_evidence_refs" => Array(evidence_refs),
          "proposed_by" => record["employee_owner_ref"],
          "chronology" => { "created_at" => created }
        }

        problem = Correction.proposal_problem(proposal, rows: rows)
        raise Rejected.new(CORRECTION_PROPOSAL_INVALID, problem) unless problem.nil?

        # 同樣的提案重放是 idempotent（內容位址）。
        existing = rows.find { |r| r[:row_id] == proposal["proposal_id"] }
        return existing[:resource] unless existing.nil?

        insert_row!(kind: Correction::PROPOSAL_KIND, resource: proposal,
                    idempotency_key: "correction:#{proposal["proposal_id"]}",
                    surface: surface, binding: binding)
        proposal
      end

      # 更正自己的查核。
      #
      # `correction_flow.steps` 是 CORRECTION_PROPOSAL → **VERIFY** → ACCEPT，
      # 所以查的是提案與它的證據，subject 是提案本身（契約的
      # `VerificationReceipt.subject_allowed_kinds` 把這兩種 subject 封閉列出）。
      #
      # 一開始我想重用「原本那筆 candidate 的查核憑證」，但那張 receipt 的
      # subject 是 candidate，拿來當更正的依據會被 evaluator 判成重放——
      # **那個拒絕是對的**：更正有沒有證據，與原記憶當初有沒有證據是兩件事。
      def verify_correction!(proposal_ref:, surface:, binding: nil)
        authorize!(surface, binding)
        rows = read_rows(surface: surface, binding: binding)
        proposal = correction_proposal!(rows, proposal_ref)

        checks = Verification.run_correction_checks(
          proposal: proposal, rows: rows, resolver: evidence_only_resolver
        )
        receipt_id = EvidenceSnapshot.verification_receipt_ref(
          EvidenceSnapshot.digest_of(JSON.generate([proposal_ref, deep_sort(checks)]))
        )
        existing = rows.find { |r| r[:row_id] == receipt_id && r[:kind] == Verification::KIND }
        return existing[:resource] unless existing.nil?

        receipt = {
          "receipt_id" => receipt_id,
          "tenant_id" => proposal["tenant_id"],
          "employee_owner_ref" => proposal["employee_owner_ref"],
          "subject_candidate_ref" => proposal["proposal_id"],
          "verification_status" => Verification.status_for(checks),
          "checks" => checks,
          "issued_by" => SURFACES.fetch(surface, surface.to_s),
          "issued_at" => now
        }
        problem = Verification.receipt_problem(receipt)
        raise Rejected.new(RECEIPT_SELF_INCONSISTENT, problem) unless problem.nil?

        insert_row!(kind: Verification::KIND, resource: receipt,
                    idempotency_key: "verify:#{receipt_id}",
                    surface: surface, binding: binding)
        receipt
      end

      # 第二步：要問使用者的那句話。**查核沒 PASS 就不該問。**
      #
      # 更正走的是**同一套**查核與確認（契約的 gate 就是那兩個 ref），
      # 所以這裡重用 `verify_candidate!` 的那條路——不另造第二套。
      # 查核的對象是**提案的 target record 當初那筆 candidate**，因為證據鏈
      # 掛在 candidate 上；record 自己沒有 support link 以外的可查核物。
      def correction_question(proposal_ref:, verification_receipt_ref:, surface:, binding: nil)
        rows = read_rows(surface: surface, binding: binding)
        proposal = correction_proposal!(rows, proposal_ref)
        record = rows.find { |r| r[:row_id] == proposal["target_record_ref"] }[:resource]
        # subject 比對與 PASS 判定都在 journal 之前——被拒時不得留下
        # ACCEPTANCE_REQUESTED（那會讓之後的 apply 找得到一筆不該存在的紀錄）。
        correction_verification!(rows, verification_receipt_ref, proposal)
        assert_target_effective!(rows, proposal["target_record_ref"])

        question = Correction.question_for(proposal, record)
        journal(surface, ACCEPTANCE_REQUESTED, Contract.requested_path, binding,
                { "subject_candidate_ref" => proposal["proposal_id"],
                  "verification_receipt_ref" => verification_receipt_ref,
                  "question" => question })

        { "question" => question,
          "proposal_ref" => proposal["proposal_id"],
          "correction_kind" => proposal["correction_kind"],
          "target_record_ref" => proposal["target_record_ref"],
          "verification_receipt_ref" => verification_receipt_ref,
          "current_content" => record.dig("content", "statement_or_structured_content"),
          "evidence_refs" => proposal["correction_evidence_refs"] }
      end

      # 第三步：使用者明確同意之後，更正才生效。
      #
      # **舊記錄那一列完全不動**（`in_place_record_overwrite` 是 forbidden，
      # 而 store 也用 trigger 擋著）。生效的方式是發一張 supersession receipt，
      # 現況由 `EffectiveState.for_record` 推導。
      def apply_correction!(proposal_ref:, verification_receipt_ref:, consent:,
                            new_record_ref: nil, surface:, binding: nil)
        authorize!(surface, binding)
        rows = read_rows(surface: surface, binding: binding)
        proposal = correction_proposal!(rows, proposal_ref)
        correction_verification!(rows, verification_receipt_ref, proposal)

        # 確認走同一套 `Acceptance`，但 subject 是提案本身。
        problem = Acceptance.problem(consent,
                                     candidate: { "candidate_id" => proposal["proposal_id"] })
        raise Rejected.new(CORRECTION_NOT_ACCEPTED, problem) unless problem.nil?

        acceptance_request!(candidate: { "candidate_id" => proposal["proposal_id"] },
                            verification: { "receipt_id" => verification_receipt_ref },
                            question: consent["question"])

        acceptance = build_correction_acceptance(
          proposal: proposal, consent: consent,
          verification_receipt_ref: verification_receipt_ref, surface: surface, rows: rows
        )

        # 拒絕只留痕，不生效——與升格同一條原則。這條路沒有第二列要落地，
        # 所以不需要跨列的原子性。
        unless Acceptance.accepted?(consent)
          commit_prepared!([prepare_row!(kind: Acceptance::KIND, resource: acceptance,
                                         idempotency_key: "accept:#{acceptance["acceptance_ref"]}")],
                           surface: surface, binding: binding)
          return { acceptance: acceptance, receipt: nil }
        end

        receipt = build_supersession(proposal: proposal, acceptance: acceptance,
                                     verification_receipt_ref: verification_receipt_ref,
                                     new_record_ref: new_record_ref)
        self_check = Correction.receipt_problem(receipt, proposal: proposal)
        raise Rejected.new("PMR_SUPERSESSION_RECEIPT_SELF_INCONSISTENT", self_check) unless self_check.nil?

        # **精確重放要在「target 還有效嗎」之前判。**
        #
        # review 第 3 輪 P1：原本先檢查 target effective，所以**第一次其實成功
        # 的請求，在網路逾時後原封不動重試會收到
        # PMR_CORRECTION_TARGET_NOT_EFFECTIVE** ——它已經不 effective，正是因為
        # 那次請求成功了。既有的 idempotent replay 語意是「逐欄相同的重放是
        # 合法 no-op」，這裡要先認出那個情形。
        #
        # 內容**不同**的第二次更正仍然被擋（下面的 effective 檢查 ＋ store 綁
        # target 的 idempotency key 兩道）。
        # **比對 id 並回傳既存那張**，不是比對整個 receipt。
        #
        # 我第一版比對整個 hash，但 receipt 帶 `chronology.created_at`——
        # 隔一秒重試內容就不同，於是認不出重放，reviewer 報的那個 bug 會回來。
        # 自己用變異測出來的：同秒內測試會綠，隔 1.2 秒就
        # `PMR_CORRECTION_TARGET_NOT_EFFECTIVE`。**與 verification／acceptance
        # 兩種 receipt 被抓過的是同一個坑**（repair-01 的 P1-4a）。
        #
        # 比 id 是安全的：`receipt_id` 是 (proposal, acceptance, new_record_ref)
        # 的內容位址，所以 id 相同代表有意義的欄位都相同，差的只有時刻——
        # 而時刻應該保留第一次的，那才是事實。
        existing = rows.find do |r|
          r[:row_id] == receipt["receipt_id"] && r[:kind] == Correction::RECEIPT_KIND
        end
        unless existing.nil?
          return { acceptance: acceptance, receipt: existing[:resource], replayed: true }
        end

        assert_target_effective!(rows, proposal["target_record_ref"])

        # **acceptance 與 supersession 一起落地或一起不落地。**
        #
        # review 第 3 輪 P1 的第二個反例：原本 acceptance 先自己寫入、再驗
        # supersession 並另開交易——於是 SUPERSEDE 少帶 new_record_ref 時，
        # 系統留下「使用者已接受這次更正」的 receipt，而更正根本沒生效
        # （acceptance 1 → 2、supersession 0）。
        #
        # 升格那條路早就有這個保護（acceptance ＋ links ＋ Record 同一交易），
        # **我做了卻沒套到更正** ——這已經是第三個同形狀的遺漏，所以本輪另立
        # 一支 gate 對照表（test/gate_parity.rb）把升格有的逐條鎖住。
        # **順序與 pending 都重要**：supersession 的 `personal_acceptance_ref`
        # 必須解析得到，而 acceptance 這時還沒落地，所以要把它當成
        # 「即將一起落地的那批」餵進判定——與升格的 Record／links 同一做法。
        prepared = [prepare_row!(kind: Acceptance::KIND, resource: acceptance,
                                 idempotency_key: "accept:#{acceptance["acceptance_ref"]}")]
        prepared << prepare_row!(
          kind: Correction::RECEIPT_KIND, resource: receipt,
          idempotency_key: "supersede-target:#{proposal["target_record_ref"]}",
          pending: prepared
        )
        commit_prepared!(prepared, surface: surface, binding: binding)
        { acceptance: acceptance, receipt: receipt }
      end

      # 更正那一側的查核憑證解析。
      #
      # ## 為什麼這支只剩三行
      #
      # review 連**四次**找到「升格有、更正沒有」的 gate：subject 綁定、
      # store 的唯一性、原子落地＋精確重放，然後是這一條——**完整解析**。
      #
      # 前三次我都是「再補一條判斷」，第四次 reviewer 一句話點破為什麼補不完：
      #
      # > 八條清單的固定數量只能證明八條沒少，不能證明 gate inventory 完整
      #
      # 所以根本問題不是清單不夠長，是**我寫了平行實作而不是重用**。只要兩條
      # 路徑各有一份判定，升格那邊加的任何新 gate 就不會自動套到更正。
      #
      # 修法：這支**呼叫 `Verification.receipt_problem`**——與升格的
      # `verification_row!` 同一支 parser。於是 checks 與 status 的一致性、
      # subject 綁定、tenant／owner 綁定、基本形狀，全部一次到位；
      # 以後 parser 加什麼，更正自動跟著有。
      #
      # 實測反例（直接 SQL 插一張持久化的偽造 receipt：subject 對、
      # status=PASS、checks 卻是 FAIL、identity 錯、issued_by=CALLER_FORGED）：
      # 修前 `correction_question` 與 `apply_correction!` 都成功並寫入
      # supersession；修後兩者都在 journal 之前被拒。
      #
      # **產品不得信任持久化的列。** 那一列可能是舊版本或直接存取寫進去的。
      private def correction_verification!(rows, receipt_ref, proposal)
        row = rows.find { |r| r[:row_id] == receipt_ref && r[:kind] == Verification::KIND }
        raise Rejected.new("PMR_VERIFICATION_RECEIPT_UNKNOWN", receipt_ref.to_s) if row.nil?

        # proposal 映成 parser 要的 subject identity 形狀（parser 以
        # `candidate_id` 認 subject，更正的 subject 就是提案本身）。
        subject = { "candidate_id" => proposal["proposal_id"],
                    "tenant_id" => proposal["tenant_id"],
                    "employee_owner_ref" => proposal["employee_owner_ref"] }
        problem = Verification.receipt_problem(row[:resource], candidate: subject)
        raise Rejected.new("PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT", problem) unless problem.nil?

        must_be = Correction.gate.fetch("verification_status_must_be")
        unless row[:resource]["verification_status"] == must_be
          raise Rejected.new("PMR_VERIFICATION_NOT_PASSED",
                             "查核結果是 #{row[:resource]["verification_status"]}，" \
                             "不得請使用者確認更正")
        end

        row[:resource]
      end

      # target 現在還是「有效的記憶」嗎。
      #
      # review NO_GO P1-2：原本只檢查 Record 存在，所以已經作廢的那筆可以被
      # 再更正一次，而且兩張 receipt 同秒時 EffectiveState 與回報值會分裂。
      private def assert_target_effective!(rows, record_ref)
        idx = EffectiveState.index(rows)
        state = EffectiveState.for_record(record_ref, idx)
        return if state["effective"]

        raise Rejected.new(CORRECTION_TARGET_NOT_EFFECTIVE,
                           "那筆記憶現在是 #{state["state"]}（#{state["standing"]}），" \
                           "不能再更正一次；要改就對**現在有效的**那一筆提出更正")
      end

      private def correction_proposal!(rows, ref)
        row = rows.find { |r| r[:row_id] == ref && r[:kind] == Correction::PROPOSAL_KIND }
        raise Rejected.new(CORRECTION_PROPOSAL_UNKNOWN, ref.to_s) if row.nil?

        row[:resource]
      end

      # 更正的確認紀錄：重用 AcceptanceReceipt，subject 是提案。
      #
      # **只建構，不落地** ——落地由呼叫端與 supersession 一起 commit，
      # 否則會留下「已接受但沒生效」的半套狀態。
      private def build_correction_acceptance(proposal:, consent:, verification_receipt_ref:,
                                              surface:, rows:)
        ref = EvidenceSnapshot.acceptance_receipt_ref(
          EvidenceSnapshot.digest_of(JSON.generate(
            [proposal["proposal_id"], verification_receipt_ref,
             consent["decision"], consent["answer"]]
          ))
        )
        prior = rows.find { |r| r[:row_id] == ref && r[:kind] == Acceptance::KIND }
        return prior[:resource] unless prior.nil?

        { "acceptance_ref" => ref,
          "tenant_id" => proposal["tenant_id"],
          "employee_owner_ref" => proposal["employee_owner_ref"],
          "subject_candidate_ref" => proposal["proposal_id"],
          "verification_receipt_ref" => verification_receipt_ref,
          "question" => consent["question"],
          "answer" => consent["answer"],
          "decided_by" => Acceptance::DECIDED_BY,
          "decision" => consent["decision"],
          "issued_by" => SURFACES.fetch(surface, surface.to_s),
          "issued_at" => now }
      end

      private def build_supersession(proposal:, acceptance:, verification_receipt_ref:,
                                     new_record_ref:)
        kind = proposal["correction_kind"]
        receipt = {
          "receipt_id" => EvidenceSnapshot.supersession_receipt_ref(
            EvidenceSnapshot.digest_of(JSON.generate(
              [proposal["proposal_id"], acceptance["acceptance_ref"], new_record_ref]
            ))
          ),
          "tenant_id" => proposal["tenant_id"],
          "employee_owner_ref" => proposal["employee_owner_ref"],
          "origin_proposal_ref" => proposal["proposal_id"],
          "target_record_ref" => proposal["target_record_ref"],
          "correction_kind" => kind,
          # **永遠保有 old_record_ref** ——那是 history_erasure 的反證。
          "old_record_ref" => proposal["target_record_ref"],
          # 狀態由 correction_kind 依契約映射，不收呼叫端的值。
          "resulting_record_status" => Correction.status_for(kind),
          "verification_status" => Correction.gate.fetch("verification_status_must_be"),
          "verification_receipt_ref" => verification_receipt_ref,
          "personal_acceptance_ref" => acceptance["acceptance_ref"],
          "chronology" => { "created_at" => now }
        }
        receipt["new_record_ref"] = new_record_ref if Correction.requires_new_record?(kind)
        receipt
      end
    end
  end
end
