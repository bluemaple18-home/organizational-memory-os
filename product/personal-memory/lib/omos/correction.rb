# frozen_string_literal: true

module OMOS
  # 改掉記錯的（SSP-293 `correction_flow`）。
  #
  # ## 契約怎麼說
  #
  #   steps     CORRECTION_EVIDENCE → CORRECTION_PROPOSAL → VERIFY → ACCEPT
  #             → AMEND_INVALIDATE_OR_SUPERSEDE
  #   gate      verification_status 必須 PASS，且要有 verification_receipt_ref
  #             ＋ personal_acceptance_ref
  #   forbidden history_erasure／in_place_record_overwrite／skip_verification
  #             ／skip_acceptance／receipt_mutation
  #
  # ## 「移到新狀態」不是改那一列
  #
  # 契約的 statement 說舊記錄 "moves to the lifecycle status mapped from
  # correction_kind"，但同一份契約的 `forbidden` 也列著
  # `in_place_record_overwrite`，而 store 用 SQLite trigger 擋 UPDATE
  # （實測過，直接 ConstraintException）。
  #
  # 所以「移到」不能解讀成改那一列。沿用升格與召回已經立好的做法：
  # 列上的 `record_status` 永遠是建立當時的 ACTIVE，現況由
  # `MemorySupersessionReceipt` 表達、經 `EffectiveState` 推導。
  #
  # 這同時滿足 `history_erasure: forbidden`——舊列原封不動留著，
  # receipt 永遠保有 `old_record_ref`。
  module Correction
    PROPOSAL_KIND = "MemoryCorrectionProposal"
    RECEIPT_KIND = "MemorySupersessionReceipt"
    RECORD_KIND = "PersonalMemoryRecord"

    AMEND = "AMEND"
    INVALIDATE = "INVALIDATE"
    SUPERSEDE = "SUPERSEDE"

    module_function

    # 三種 kind 與它們映射到的狀態——**從契約讀，產品端不重列**。
    def kinds(spec = Contract.spec)
      spec.fetch("correction_flow").fetch("contract").fetch("correction_kinds")
    end

    def status_for(kind, spec = Contract.spec)
      kinds(spec)[kind]
    end

    def gate(spec = Contract.spec)
      spec.fetch("correction_flow").fetch("contract").fetch("gate")
    end

    def requires_new_record?(kind, spec = Contract.spec)
      kind == SUPERSEDE &&
        spec.fetch("correction_flow").fetch("contract")
            .fetch("supersede_requires_new_record_ref") == true
    end

    # 更正提案的完整性。回 nil 代表沒問題。
    #
    # `rows` 要一起傳，因為 target 與證據都**必須解析得到**——
    # 「ref 形狀合法」不等於「那個東西存在」，那是這個專案已經被 review
    # 抓過兩次的同一類缺陷。
    def proposal_problem(proposal, rows:, spec: Contract.spec)
      return "沒有 proposal" unless proposal.is_a?(Hash)

      kind = proposal["correction_kind"]
      unless kinds(spec).key?(kind)
        return "correction_kind=#{kind.inspect} 不在 #{kinds(spec).keys.join("／")} 內"
      end

      evidence = proposal["correction_evidence_refs"]
      unless evidence.is_a?(Array) && !evidence.empty?
        return "correction_evidence_refs 必須是非空陣列——沒有證據的更正只是改口"
      end

      target_ref = proposal["target_record_ref"]
      target = rows.find { |r| r[:row_id] == target_ref && r[:kind] == RECORD_KIND }
      return "target_record_ref 解析不到任何已存在的記憶" if target.nil?

      record = target[:resource]
      unless record["tenant_id"] == proposal["tenant_id"] &&
             record["employee_owner_ref"] == proposal["employee_owner_ref"]
        return "target 記憶的 tenant／owner 與提案不符（不得更正別人的記憶）"
      end

      nil
    end

    # receipt 的解析（消費端用）。與既有兩種 receipt 同形：不是 present?。
    def receipt_problem(receipt, proposal: nil, spec: Contract.spec)
      return "receipt 不是 map" unless receipt.is_a?(Hash)

      %w[receipt_id tenant_id employee_owner_ref origin_proposal_ref target_record_ref
         correction_kind old_record_ref resulting_record_status verification_status].each do |f|
        return "receipt 缺 #{f}" if receipt[f].nil?
      end
      return "receipt 缺 chronology.created_at" if receipt.dig("chronology", "created_at").nil?

      kind = receipt["correction_kind"]
      expected = status_for(kind, spec)
      return "correction_kind=#{kind.inspect} 不認識" if expected.nil?
      unless receipt["resulting_record_status"] == expected
        return "resulting_record_status=#{receipt["resulting_record_status"].inspect} " \
               "與 #{kind} 依契約映射出的 #{expected.inspect} 不一致"
      end

      unless receipt["old_record_ref"] == receipt["target_record_ref"]
        return "old_record_ref 必須等於 target_record_ref"
      end

      must_be = gate(spec).fetch("verification_status_must_be")
      unless receipt["verification_status"] == must_be
        return "verification_status 必須是 #{must_be}（skip_verification 是 forbidden）"
      end
      gate(spec).fetch("requires").each do |f|
        return "gate 要求 #{f}" if receipt[f].to_s.strip.empty?
      end

      if requires_new_record?(kind, spec)
        new_ref = receipt["new_record_ref"]
        return "SUPERSEDE 必須指名 new_record_ref" if new_ref.to_s.strip.empty?
        return "new_record_ref 不得與 old_record_ref 相同" if new_ref == receipt["old_record_ref"]
      elsif receipt.key?("new_record_ref")
        return "只有 SUPERSEDE 才帶 new_record_ref"
      end

      unless proposal.nil?
        unless receipt["origin_proposal_ref"] == proposal["proposal_id"]
          return "receipt 指的提案不是傳進來的那一份（重放）"
        end
        unless receipt["target_record_ref"] == proposal["target_record_ref"]
          return "receipt 與提案指的不是同一筆記憶"
        end
        unless receipt["correction_kind"] == proposal["correction_kind"]
          return "receipt 的 correction_kind 與提案宣告的不一致"
        end
      end

      nil
    end

    # 要問使用者的那句話。與升格同形：**必須指名這一筆**，
    # 否則 receipt 無法證明使用者同意的是哪一次更正。
    def question_for(proposal, record)
      head = record.dig("content", "statement_or_structured_content").to_s
                   .lines.first.to_s.strip.delete_prefix("#").strip
      verb = case proposal["correction_kind"]
             when INVALIDATE then "作廢這筆記憶"
             when SUPERSEDE then "用新的那筆取代這筆記憶"
             else "修正這筆記憶"
             end
      "要#{verb}嗎？（#{head[0, 50]}）［#{proposal["proposal_id"]}］"
    end
  end
end
