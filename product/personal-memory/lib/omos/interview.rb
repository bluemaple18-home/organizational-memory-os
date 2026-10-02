# frozen_string_literal: true

module OMOS
  # 關帳的對答內容（G1，Owner 裁決 2026-10-02）。
  #
  # **定位**：這不是防護，是**可稽核**。AI 可以編一段假的對答填進來——
  # 軟體層做不到不可偽造（AI 與使用者共用同一個 shell）。它做到的是：
  # **使用者是唯一看得出「那不是我說的」的人**，而對答內容會攤在他眼前。
  #
  # Owner 裁決（2026-10-02，L4 ——撤銷了先前 J1 的「保存為 closeout 列」解讀）：
  #   J1 缺／不完整的 interview → **拒絕**，並保存為 operation journal 的
  #      `CLOSEOUT_REJECTED` 稽核事件。不寫 closeouts、不佔 terminal、不清提示
  #   J2 **完整的 interview 是新 closeout 寫入的必要條件**
  #   J3 **不需要 schema 或回溯機制** ——既有 closeout 完全沒被動過
  #
  # 為什麼不是「存一筆未確認的 closeout」：契約的
  # `WRC_CLOSEOUT_AFTER_TERMINAL` 規定 terminal attempt 之後不得再追加任何
  # 東西，所以那樣會永久堵住使用者之後的正確關帳——除非把 terminal 重新
  # 定義一次，而那是 9 個以上的消費端。
  module Interview
    KEY = "interview"

    module_function

    # interview 的完整性。回 nil 代表完整。
    #
    # `selected_item_refs` 要一起傳：`decided_by` 的 key **必須與它完全對齊**
    # ——否則「逐筆可見」不成立（有選到的項目卻沒說是誰決定的，或說了一個
    # 不在這次關帳範圍內的項目）。
    def problem(interview, selected_item_refs = nil)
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

      unless selected_item_refs.nil?
        selected = selected_item_refs.is_a?(Array) ? selected_item_refs : []
        missing = selected - decided.keys
        extra = decided.keys - selected
        unless missing.empty?
          return "decided_by 缺了這次選到的項目：#{missing.first(2).inspect}"
        end
        unless extra.empty?
          return "decided_by 有不在這次關帳範圍內的項目：#{extra.first(2).inspect}"
        end
      end

      nil
    end
  end
end
