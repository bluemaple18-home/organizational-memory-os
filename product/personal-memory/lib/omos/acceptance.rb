# frozen_string_literal: true

module OMOS
  # 你確認（A6，Owner 裁決 2026-10-05「選 A」）。
  #
  # Owner 的原話：
  #   「AI 先完成查核、展示要採納的內容，再逐筆問我：『要把這筆正式收進你的
  #     記憶嗎？』我明確同意後才能升格。」
  #   「『開始回顧』『保存問答』『完成關帳』都不等於同意升格；沒回答或拒絕，
  #     就保留為提案。」
  #
  # **這個模組的全部工作就是讓那三句話變成程式層的硬條件。**
  #
  # 定位與 `Interview` 一樣是**可稽核**而非不可偽造：AI 與使用者共用同一個
  # shell，軟體攔不住一個編造答案的模型。它做到的是——答案會原樣攤在使用者
  # 眼前，而使用者是唯一看得出「那不是我說的」的人。
  #
  # 但有一件事它**確實擋得住**：把別的事件（關帳完成、interview 存檔）
  # 自動解讀成同意。那不需要信任任何人，是結構性的：沒有一條路徑能從那些
  # 事件產生 AcceptanceReceipt。
  module Acceptance
    KIND = "AcceptanceReceipt"
    SUBJECT_KIND = "PersonalMemoryCandidate"

    ACCEPTED = "ACCEPTED"
    DECLINED = "DECLINED"
    DECISIONS = [ACCEPTED, DECLINED].freeze

    # 只有 USER。AI 不能代替使用者同意——這是本模組存在的理由。
    DECIDED_BY = "USER"

    module_function

    # 問句。**必須帶上這一筆的 ref**，否則 receipt 無法證明問的是哪一筆
    # （契約的 `question_and_answer_rule`）。
    def question_for(candidate)
      kind = candidate["memory_kind"]
      head = candidate.dig("content", "statement_or_structured_content").to_s
                      .lines.first.to_s.strip.delete_prefix("#").strip
      "要把這筆正式收進你的記憶嗎？（#{kind}：#{head[0, 60]}）" \
        "［#{candidate["candidate_id"]}］"
    end

    # 使用者的答覆怎麼算「明確同意」。
    #
    # **刻意不做自然語言判斷。** 呼叫端必須傳一個明確的 decision，
    # 答案文字只是稽核用的原話。理由：如果這裡去猜「嗯」「好像可以」算不算
    # 同意，那就變成模型在替使用者決定，而那正是 Owner 要防的事。
    #
    # 沒傳 decision、傳了不認識的值、或 decision 是 DECLINED → 都不是同意。
    def problem(consent, candidate: nil)
      return "沒有 consent" unless consent.is_a?(Hash)

      decision = consent["decision"]
      unless DECISIONS.include?(decision)
        return "decision 必須是 #{DECISIONS.join("／")}，收到 #{decision.inspect}"
      end

      decided_by = consent["decided_by"]
      unless decided_by == DECIDED_BY
        return "decided_by 必須是 #{DECIDED_BY}，收到 #{decided_by.inspect}" \
               "（AI 不得代替使用者同意）"
      end

      %w[question answer].each do |f|
        v = consent[f]
        return "#{f} 必須是非空字串" unless v.is_a?(String) && !v.strip.empty?
      end

      unless candidate.nil?
        # 問句必須指名這一筆，否則「逐筆同意」不成立：一句通用的問話
        # 搭上一個「好」，可以被記到任何一筆上。
        cid = candidate["candidate_id"].to_s
        unless consent["question"].include?(cid)
          return "question 必須指名本筆 candidate（#{cid[-12..]}），" \
                 "否則這張 receipt 無法證明使用者同意的是哪一筆"
        end
      end

      nil
    end

    def accepted?(consent)
      consent.is_a?(Hash) && consent["decision"] == ACCEPTED &&
        consent["decided_by"] == DECIDED_BY
    end

    # receipt 的解析（消費端用）。與 Verification 同形：不是 present?。
    def receipt_problem(receipt, candidate: nil, verification_receipt: nil)
      return "receipt 不是 map" unless receipt.is_a?(Hash)

      %w[acceptance_ref tenant_id employee_owner_ref subject_candidate_ref
         verification_receipt_ref question answer decided_by decision
         issued_by issued_at].each do |f|
        return "receipt 缺 #{f}" if receipt[f].nil?
      end

      return "decided_by 必須是 #{DECIDED_BY}" unless receipt["decided_by"] == DECIDED_BY
      unless DECISIONS.include?(receipt["decision"])
        return "decision=#{receipt["decision"].inspect} 不在契約列舉內"
      end

      unless candidate.nil?
        unless receipt["subject_candidate_ref"] == candidate["candidate_id"]
          return "receipt 的 subject_candidate_ref 不是本 candidate（重放）"
        end
        unless receipt["tenant_id"] == candidate["tenant_id"] &&
               receipt["employee_owner_ref"] == candidate["employee_owner_ref"]
          return "receipt 的 tenant／owner 與 candidate 不符"
        end
      end

      unless verification_receipt.nil?
        unless receipt["verification_receipt_ref"] == verification_receipt["receipt_id"]
          return "receipt 指的查核憑證不是傳進來的那一張"
        end
        unless verification_receipt["verification_status"] == "PASS"
          return "查核憑證不是 PASS，不得據以同意升格"
        end
      end

      nil
    end
  end
end
