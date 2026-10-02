# frozen_string_literal: true

module OMOS
  # 關帳的對答內容（G1，Owner 裁決 2026-10-02）。
  #
  # **定位**：這不是防護，是**可稽核**。AI 可以編一段假的對答填進來——
  # 軟體層做不到不可偽造（AI 與使用者共用同一個 shell）。它做到的是：
  # **使用者是唯一看得出「那不是我說的」的人**，而對答內容會攤在他眼前。
  #
  # Owner 裁決的三條：
  #   J1 沒有／不完整的 interview **照實保存**，但**不清提示**
  #   J2 interview 對保存**非必填**；完整的 interview 是
  #      「標記已確認 ＋ 清掉提示」的**必要條件**
  #   J3 **不回溯**。本機制之前的 closeout 仍算已確認
  module Interview
    KEY = "interview"
    # 產品蓋的章。**由 Runtime 寫入時覆寫，呼叫端填的會被蓋掉** ——
    # 否則 AI 只要省略這個鍵就能假裝自己是 J3 的舊資料。
    SCHEMA_KEY = "interview_schema"
    SCHEMA = 1

    module_function

    # 這一筆 closeout 算不算「使用者已回顧確認」。
    #
    # **沒有 schema 章 → 舊資料 → 算確認**（J3 不回溯）。
    def confirmed?(payload)
      return true unless payload.is_a?(Hash)
      return true if payload[SCHEMA_KEY].nil?

      problem(payload[KEY]).nil?
    end

    # interview 的完整性。回 nil 代表完整。
    def problem(interview)
      return "沒有 interview" unless interview.is_a?(Hash)

      questions = interview["questions"]
      answers = interview["answers"]
      decided = interview["decided_by"]
      # **逐項要求非空字串**（review P2）：原本只驗陣列非空與數量一致，
      # 所以 `questions: [""]`、`answers: [nil]` 也算完整——那等於沒有任何
      # 可稽核內容卻能清掉提示。
      nonempty = ->(v) { v.is_a?(String) && !v.strip.empty? }
      return "questions 必須是非空陣列" unless questions.is_a?(Array) && !questions.empty?
      return "answers 必須是非空陣列" unless answers.is_a?(Array) && !answers.empty?
      return "questions 每一項必須是非空字串" unless questions.all?(&nonempty)
      return "answers 每一項必須是非空字串" unless answers.all?(&nonempty)
      unless questions.size == answers.size
        return "questions（#{questions.size}）與 answers（#{answers.size}）數量不一致"
      end
      return "decided_by 必須是 map" unless decided.is_a?(Hash)

      bad = decided.reject { |_, v| %w[USER AI].include?(v) }
      return "decided_by 的值只能是 USER／AI：#{bad.keys.first(2).inspect}" unless bad.empty?

      nil
    end
  end
end
