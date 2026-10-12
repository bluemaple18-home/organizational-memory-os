# frozen_string_literal: true
#
# Runtime 的「關帳」切片（原 runtime.rb 419–499 行，逐字搬移、僅縮排 +2）。
#
# **這是搬位置，不是重新設計**（重構卡 CARD-PERSONAL-RUNTIME-REFACTOR-20261005）。
# 行為完全不變：方法仍從 `OMOS::Runtime` 叫得到，常數仍可寫 `Runtime::X`。
#
# 巢狀在 `class Runtime` 裡面，是為了讓裡面不加前綴的常數照原詞法範圍解析。
# `CLOSEOUT_REJECTED` 留在 runtime.rb 本體（`operation_log` 也用它）。

module OMOS
  class Runtime
    module CloseoutSlice
      # 關帳在場確認的注入點。
      #
      # **產品碼不得注入** ——預設就是真的 `Presence`，測試要注入 double 必須在
      # 測試原始碼裡看得見（驗收 C6 有原始碼層斷言）。這樣「測試用了假的」
      # 永遠是可見的，不會變成預設行為。
      attr_writer :presence

      def presence = @presence || Presence

      # 關帳。**在場確認在最前面。**
      #
      # 三個受支援入口（`cmd_closeout`、`cmd_review_closeout`、MCP
      # `CloseoutTool`）全部匯入這一支，所以 gate 放這裡就覆蓋全部——
      # 這是 Record guard 那一輪的教訓：guard 放最深的共用入口，不要在每個
      # 公開入口各放一個（會讓人以為每個都承重，而實際只有深的那個是）。
      #
      # 明確不在宣稱範圍：直接竄改 Store。
      def commit_closeout(closeout:, surface:, binding: nil)
        authorize!(surface, binding)
        raise Rejected, "PMR_CLOSEOUT_NOT_MAP" unless closeout.is_a?(Hash)

        period_id = closeout["review_period_id"]
        unless period_id.is_a?(String) && !period_id.strip.empty?
          raise Rejected, "PMR_CLOSEOUT_REVIEW_PERIOD_ID_INVALID"
        end

        # **對答內容是寫入 closeout 的必要條件**（Owner 裁決 2026-10-02，L4）。
        #
        # 缺／不完整就**拒絕**，並把這次嘗試寫進既有的 operation journal。
        # 不寫 closeouts、不佔 terminal 名額、不清提示。
        #
        # 為什麼是拒絕而不是「存一筆未確認的 closeout」：契約的
        # `WRC_CLOSEOUT_AFTER_TERMINAL` 規定 terminal attempt 之後不得再追加
        # 任何東西，所以存一筆未確認的 terminal closeout 會**永久堵住**使用者
        # 之後的正確關帳——除非把 terminal 重新定義一次，而那是 9 個以上的
        # 消費端（上一版就是這樣失敗的）。
        #
        # **順序**：在 presence 之前。明知會拒絕還跳 Touch ID 是在騷擾使用者。
        # 而且要在 period_id 驗證**之後**——連哪一週都認不出來的垃圾請求
        # 不得被記成「某週的 interview 拒絕」（驗收 7）。
        interview_problem = Interview.problem(closeout[Interview::KEY],
                                              closeout["selected_item_refs"])
        unless interview_problem.nil?
          # **最小 envelope**：只記週期與原因。
          # 整份 closeout 還沒過週期契約驗證，原樣存下去等於把任意欄位
          # （含敏感內容）永久落地（review P1）。L4 需要的只有這兩件事。
          journal(surface, CLOSEOUT_REJECTED, Contract.rejected_path, binding,
                  { "review_period_id" => period_id,
                    "reason_code" => "PMR_CLOSEOUT_INTERVIEW_REQUIRED" })
          raise Rejected.new("PMR_CLOSEOUT_INTERVIEW_REQUIRED", interview_problem)
        end

        # **在場確認預設關閉**（Owner 裁決：正常回顧不得依賴指紋）。
        # 只有 install receipt 明確開啟 `closeout_presence_confirmation` 才要求。
        # 關閉時 `user_presence_at` 是 **nil，不是編一個時間**。
        presence_at = if presence.enabled?(presence_receipt_path)
                        presence.confirm!(reason: "確認關帳：#{period_id}")
                      end

        # 把這一筆接在既有歷程後面，整段交給切片 4 的共用 evaluator 判定。
        # terminal 唯一性、status／attempt 詞彙、SKIPPED catch-up 規則、
        # disposition 分類，以及 promotion identity 不得在 retry 間漂移，
        # 全部來自那一份實作。
        history = store.closeouts_for(period_id) + [closeout]
        problem = Contract.closeout_history_problem(period_id, history)
        raise Rejected.new("PMR_CLOSEOUT_FAILS_WEEKLY_CYCLE_CONTRACT", problem) unless problem.nil?

        terminal = Contract::CloseoutHistory::TERMINAL_STATUSES.include?(closeout["final_status"])
        store.transaction do
          store.db.execute(
            "INSERT INTO closeouts (review_period_id, attempt_seq, final_status, is_terminal, payload_json, committed_at) " \
            "VALUES (?,?,?,?,?,?)",
            [period_id, store.next_attempt_seq(period_id), closeout["final_status"],
             terminal ? 1 : 0, JSON.generate(closeout), now]
          )
        end
        journal(surface, "CLOSEOUT_COMMIT", Contract.write_path, binding, closeout)
        # `user_presence_at` ——**不是** informed_consent，**不是** accepted_by_human。
        # 它只代表「有人在那個時刻碰了感測器」（卡 §1，Owner 明訂的措辭）。
        { review_period_id: period_id, terminal: terminal, user_presence_at: presence_at }
      end
    end
  end
end
