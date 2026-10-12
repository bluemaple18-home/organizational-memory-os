# frozen_string_literal: true
#
# Runtime 的「查核」切片（原 runtime.rb 390–538 行，逐字搬移、僅縮排 +2）。
#
# **這是搬位置，不是重新設計**（重構卡 CARD-PERSONAL-RUNTIME-REFACTOR-20261005）。
# 行為完全不變：方法仍從 `OMOS::Runtime` 叫得到，常數仍可寫 `Runtime::X`。
#
# 巢狀在 `class Runtime` 裡面，是為了讓裡面不加前綴的常數（`Rejected`、
# `SURFACES`…）照原詞法範圍解析；頂層 module 會 NameError。
# 本切片用的三個錯誤碼常數（`RECEIPT_CALLER_ISSUED` 等）留在 runtime.rb 本體。

module OMOS
  class Runtime
    module VerificationSlice
      def reject_caller_issued_receipt!
        raise Rejected.new(RECEIPT_CALLER_ISSUED,
                           "VerificationReceipt 只能由 Runtime 的查核路徑發行；" \
                           "verification_status 與 issued_by 都不得由呼叫端提供")
      end

      # 對一筆 candidate 跑查核，發一張 receipt。
      #
      # **順序**：授權 → 讀（journal）→ 跑 check → 推導 status → 寫 receipt。
      # status 由 checks 推導，`issued_by` 由 Runtime 填自己的 surface——
      # 兩者都不收呼叫端的值。
      def verify_candidate!(candidate_ref:, surface:, binding: nil)
        authorize!(surface, binding)

        rows = read_rows(surface: surface, binding: binding)
        row = rows.find { |r| r[:row_id] == candidate_ref && r[:kind] == Verification::SUBJECT_KIND }
        raise Rejected.new(CANDIDATE_UNKNOWN, candidate_ref.to_s) if row.nil?

        candidate = row[:resource]
        checks = Verification.run_checks(candidate: candidate, rows: rows)
        checks += Verification.resolve_evidence_checks(
          candidate: candidate, rows: rows, resolver: evidence_resolver
        )

        # receipt_id 由「candidate ＋ checks」推導，與 capture 那四個 ref
        # 用同一個確定性產生器。見 EvidenceSnapshot#verification_receipt_ref。
        digest = EvidenceSnapshot.digest_of(
          JSON.generate([candidate["candidate_id"], deep_sort(checks)])
        )
        receipt_id = EvidenceSnapshot.verification_receipt_ref(digest)

        # review NO_GO P1-4a：id 的 digest **不含** `issued_at`，但列的 canonical
        # 含它。所以隔一秒重新查核會算出同一個 id、不同的內容 →
        # `PMR_IN_PLACE_ROW_OVERWRITE`。先前那條「重放是 idempotent」的測試會綠，
        # 純粹因為它跑在同一秒內。
        #
        # 修法是**重放既有那張**：同一筆 candidate、同樣的 checks，結論就是同一
        # 張憑證，它的 `issued_at` 是第一次查核的時刻——那才是事實。
        existing = rows.find { |r| r[:row_id] == receipt_id && r[:kind] == Verification::KIND }
        return existing[:resource] unless existing.nil?

        receipt = {
          "receipt_id" => receipt_id,
          "tenant_id" => candidate["tenant_id"],
          "employee_owner_ref" => candidate["employee_owner_ref"],
          "subject_candidate_ref" => candidate["candidate_id"],
          "verification_status" => Verification.status_for(checks),
          "checks" => checks,
          "issued_by" => SURFACES.fetch(surface, surface.to_s),
          "issued_at" => now
        }

        # 自我一致性：發出去之前先用消費端那支解析器驗自己。
        # 這樣「發行端與消費端用不同判準」不可能發生。
        problem = Verification.receipt_problem(receipt, candidate: candidate)
        raise Rejected.new(RECEIPT_SELF_INCONSISTENT, problem) unless problem.nil?

        insert_row!(kind: Verification::KIND, resource: receipt,
                    idempotency_key: "verify:#{receipt["receipt_id"]}",
                    surface: surface, binding: binding)

        receipt
      end

      # 把 receipt 讀回來並**解析**（A3：不是 present?）。
      # 回傳 receipt 本體；解析不過就 raise，呼叫端拿不到半套結果。
      def resolve_verification_receipt!(receipt_ref:, candidate_ref:, surface:, binding: nil)
        rows = read_rows(surface: surface, binding: binding)
        row = rows.find { |r| r[:row_id] == receipt_ref && r[:kind] == Verification::KIND }
        raise Rejected.new("PMR_VERIFICATION_RECEIPT_UNKNOWN", receipt_ref.to_s) if row.nil?

        cand = rows.find { |r| r[:row_id] == candidate_ref && r[:kind] == Verification::SUBJECT_KIND }
        raise Rejected.new(CANDIDATE_UNKNOWN, candidate_ref.to_s) if cand.nil?

        problem = Verification.receipt_problem(row[:resource], candidate: cand[:resource])
        raise Rejected.new("PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT", problem) unless problem.nil?

        row[:resource]
      end

      # evidence 是否真的解析得到。讀檔案系統，所以留在 Runtime，
      # 不放進純函式的 Verification 模組。
      # review NO_GO P1-5：上一版只解析 `evidence_ref`，`source_anchor_ref` 只驗
      # 非空與 URN 外形，所以把 anchor 換成不存在的值仍然得到 PASS。契約的
      # `required_support.must_resolve_to` 寫的是 **RawEvidenceEnvelope ＋
      # SourceAnchor 兩者**，所以那條 check 當時沒有做到它宣稱的事。
      #
      # 現在要求三件事同時成立：evidence 與 anchor 解析到**同一份** envelope、
      # 而且 `source_anchor_profile` 與 link 上宣稱的相同。只比對其中一個，
      # 會讓「拿 A 的證據搭 B 的 anchor」通過。
      def evidence_resolver
        lambda do |link|
          evidence_ref = link.is_a?(Hash) ? link["evidence_ref"] : link
          anchor_ref = link.is_a?(Hash) ? link["source_anchor_ref"] : nil
          profile = link.is_a?(Hash) ? link["source_anchor_profile"] : nil
          unless evidence_ref.is_a?(String) && !evidence_ref.empty?
            return [false, "evidence_ref 缺"]
          end

          env = envelope_for(evidence_ref)
          return [false, "找不到 evidence_ref 對應的 envelope"] if env.nil?

          unless env["source_anchor_ref"] == anchor_ref
            return [false, "envelope 的 source_anchor_ref 與 link 宣稱的不符" \
                           "（link=#{anchor_ref.to_s[-12..].inspect}）"]
          end
          unless profile.nil? || env["source_anchor_profile"] == profile
            return [false, "envelope 的 source_anchor_profile=" \
                           "#{env["source_anchor_profile"].inspect} 與 link 的 #{profile.inspect} 不符"]
          end

          [true, "evidence 與 source anchor 解析到同一份 envelope（profile #{profile}）"]
        end
      end

      # 更正證據用的 resolver。
      #
      # **刻意與 `evidence_resolver` 分開，不用「key 在不在」隱式切換模式。**
      # support link 的那支要求 evidence 與 anchor 指向同一份 envelope；
      # 更正證據只是一個 evidence ref，沒有 anchor 宣稱可以交叉比對，
      # 所以解析的定義不同。用同一支再靠參數形狀分流，下一個讀的人會以為
      # 更正也驗了 anchor——而它沒有。
      def evidence_only_resolver
        lambda do |input|
          ref = input.is_a?(Hash) ? input["evidence_ref"] : input
          return [false, "evidence_ref 缺"] unless ref.is_a?(String) && !ref.empty?

          envelope_for(ref).nil? ? [false, "找不到對應的 evidence envelope"]
                                : [true, "evidence envelope 解析到"]
        end
      end

      private def envelope_for(evidence_ref)
        dir = EvidenceSnapshot.root(store.path)
        return nil unless Dir.exist?(dir)

        Dir.children(dir).each do |d|
          path = File.join(dir, d, EvidenceSnapshot::ENVELOPE)
          next unless File.file?(path)

          env = begin
            JSON.parse(File.read(path))
          rescue StandardError
            next
          end
          return env if env["evidence_ref"] == evidence_ref
        end
        nil
      end
    end
  end
end
