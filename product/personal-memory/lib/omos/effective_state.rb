# frozen_string_literal: true

module OMOS
  # 一筆提案「現在到底是什麼狀態」的**單一來源**。
  #
  # ## 為什麼需要它
  #
  # store 是 append-only，所以 candidate 那一列的 `candidate_status` 永遠是
  # **建立當時**的 `PROPOSED`；升格不會、也不該回去改它（改了就是
  # `in_place_record_overwrite`）。於是「現在被接受了」這件事只能從憑證鏈反查：
  #
  #   Record.origin_candidate_ref  → 這筆已升格
  #   AcceptanceReceipt.decision   → 問過了，答案是什麼
  #   VerificationReceipt.status   → 查核過了，結果是什麼
  #
  # 升格卡只在 `ReviewQueue` 做了這個反查（不做會造成同一筆每週被重問，
  # 是功能性失效）。接著做召回時**又要在第二個地方寫同一個反查**——
  # 那正是該停下來抽共用投影的訊號，不是補第二份。
  #
  # reviewer 在升格卡的 P2 也指出同一件事：應建立單一 effective candidate
  # state 投影供 inbox、review queue、read 共用。
  #
  # ## 定位
  #
  # **純投影，不是權限層。** 它只回答「狀態是什麼」，不決定誰能看——
  # 授權仍然只在 Runtime。所以它可以被任何已經拿到列的呼叫端使用，
  # 而且不可能因此放寬任何讀取權限。
  module EffectiveState
    RECORD_KIND = "PersonalMemoryRecord"
    CANDIDATE_KIND = "PersonalMemoryCandidate"
    VERIFICATION_KIND = "VerificationReceipt"
    ACCEPTANCE_KIND = "AcceptanceReceipt"
    SUPERSESSION_KIND = "MemorySupersessionReceipt"

    # 對外的狀態詞彙。**刻意與契約的 `candidate_status` 列舉不同名**，
    # 因為它回答的是不同的問題：那個是「建立時宣告的 lifecycle 狀態」，
    # 這個是「依現存憑證推導出的現況」。同名會讓人以為可以互換。
    # Record 的現況。與 candidate 那組分開命名，因為它們是不同的東西。
    #
    # 一樣**不是**列上的值：契約的 correction_flow 禁止
    # `in_place_record_overwrite`，所以舊記錄的 `record_status` 永遠是建立
    # 當時的 ACTIVE，「現在被取代／作廢了」由 MemorySupersessionReceipt 表達。
    RECORD_ACTIVE = "ACTIVE"
    RECORD_SUPERSEDED = "SUPERSEDED"
    RECORD_INVALIDATED = "INVALIDATED"

    PROPOSED = "PROPOSED"                 # 還沒查核，也還沒問過
    VERIFIED = "VERIFIED"                 # 查核過了，還沒問
    VERIFICATION_FAILED = "VERIFICATION_FAILED"
    DECLINED = "DECLINED"                 # 問過了，你說不要——仍是提案
    PROMOTED = "PROMOTED"                 # 已升格成記憶

    module_function

    # 建一次索引，之後逐筆查 O(1)。呼叫端只讀一次 store。
    def index(rows)
      promoted = {}
      verifications = {}
      acceptances = {}
      supersessions = {}

      rows.each do |r|
        res = r[:resource]
        next unless res.is_a?(Hash)

        case r[:kind]
        when RECORD_KIND
          ref = res["origin_candidate_ref"]
          promoted[ref] = r[:row_id] if ref
        when VERIFICATION_KIND
          ref = res["subject_candidate_ref"]
          # 同一筆可能有多張（結論變了會換 id）。留**最新發出**的那張。
          if ref && (verifications[ref].nil? ||
                     verifications[ref]["issued_at"].to_s < res["issued_at"].to_s)
            verifications[ref] = res
          end
        when ACCEPTANCE_KIND
          ref = res["subject_candidate_ref"]
          if ref && (acceptances[ref].nil? ||
                     acceptances[ref]["issued_at"].to_s < res["issued_at"].to_s)
            acceptances[ref] = res
          end
        when SUPERSESSION_KIND
          ref = res["target_record_ref"]
          # 同一筆理論上只會被更正一次（更正後它就不是 effective 的了），
          # 但真的有多張時以**最後發出**的為準，而且舊的都留著——
          # history_erasure 是 forbidden。
          if ref && (supersessions[ref].nil? ||
                     supersessions[ref].dig("chronology", "created_at").to_s <
                     res.dig("chronology", "created_at").to_s)
            supersessions[ref] = res
          end
        end
      end

      { promoted: promoted, verifications: verifications, acceptances: acceptances,
        supersessions: supersessions }
    end

    # 一筆 Record 的現況。
    def for_record(record_ref, idx)
      receipt = idx[:supersessions][record_ref]
      state = receipt ? receipt["resulting_record_status"] : RECORD_ACTIVE

      { "record_ref" => record_ref,
        "state" => state,
        "standing" => record_standing_of(state),
        "supersession_receipt_ref" => receipt && receipt["receipt_id"],
        "correction_kind" => receipt && receipt["correction_kind"],
        # SUPERSEDE 會指向接替它的那一筆；AMEND／INVALIDATE 不會。
        "replaced_by" => receipt && receipt["new_record_ref"],
        # 還算不算「現在有效的記憶」。作廢與被取代的都不算，但**都還在**。
        "effective" => state == RECORD_ACTIVE }
    end

    def record_standing_of(state)
      case state
      when RECORD_SUPERSEDED then "已被新的記憶取代（舊的仍留著）"
      when RECORD_INVALIDATED then "已作廢（記錯了，但紀錄仍留著）"
      else "有效的記憶"
      end
    end

    # 已被更正（不再 effective）的 record ref 集合。
    def corrected_refs(rows)
      index(rows)[:supersessions].keys
    end

    # 一筆 candidate 的現況。
    def for_candidate(candidate_ref, idx)
      record_ref = idx[:promoted][candidate_ref]
      verification = idx[:verifications][candidate_ref]
      acceptance = idx[:acceptances][candidate_ref]

      state = if record_ref
                PROMOTED
              elsif acceptance && acceptance["decision"] == "DECLINED"
                DECLINED
              elsif verification && verification["verification_status"] == "FAIL"
                VERIFICATION_FAILED
              elsif verification && verification["verification_status"] == "PASS"
                VERIFIED
              else
                PROPOSED
              end

      { "candidate_ref" => candidate_ref,
        "state" => state,
        # 一句給人看的話，不是欄位代號。
        "standing" => standing_of(state),
        "record_ref" => record_ref,
        "verification_status" => verification && verification["verification_status"],
        "verification_receipt_ref" => verification && verification["receipt_id"],
        "acceptance_decision" => acceptance && acceptance["decision"],
        "personal_acceptance_ref" => acceptance && acceptance["acceptance_ref"],
        # 這一筆還會不會被拿來問你。只有 PROMOTED 是終局；
        # **DECLINED 不是**——Owner 明定拒絕後仍保留為提案。
        "still_a_proposal" => state != PROMOTED }
    end

    def standing_of(state)
      case state
      when PROMOTED then "已查核並經你同意的記憶"
      when DECLINED then "問過了，你說不要——仍保留為提案"
      when VERIFICATION_FAILED then "查核沒通過，仍是提案"
      when VERIFIED then "查核通過，還沒問過你"
      else "提案，尚未驗證也未經你同意"
      end
    end

    # 已升格的 candidate ref 集合——最常用的那個問題，給它一支捷徑，
    # 這樣呼叫端不必自己翻 index 的內部結構。
    def promoted_refs(rows)
      index(rows)[:promoted].keys
    end
  end
end
