# frozen_string_literal: true

module OMOS
  # 查核（A5 ＋ A3，Owner 裁決 2026-10-05「選 A」）。
  #
  # **查核的是什麼**：不是「這段內容說的是不是真的」——軟體做不到。
  # 查的是**證據支撐是否真的解析得到**，判準全部來自契約自己的規定：
  #
  #   PersonalMemoryCandidate.required_support
  #     minimum_support_link_refs / must_resolve_to [RawEvidenceEnvelope, SourceAnchor]
  #   MemorySupportLink.forbidden
  #     model_summary_only / source_anchor_ref missing / evidence_ref missing /
  #     anchor_resolution in MISSING|AMBIGUOUS|NOT_CHECKED
  #
  # 所以 `MODEL_CONFIDENCE_NE_VERIFICATION`（契約的 core_invariant）在這裡
  # 是結構性成立的：沒有任何一條 check 讀模型的信心值。
  #
  # **為什麼 receipt 要存進 store**：`emem-promotion-gate.yaml` 的
  # `provenance_boundary` 明說它無法確認 receipt 對應到真的發生過的事，因為
  # 「there is no receipt store in this system to resolve it against」。
  # 本卡的 A3 要求 receipt **必須解析**（存在、subject 相符、未被重放），
  # 所以 receipt store 就是這張卡要補的東西——用既有 `memory_rows` 的列，
  # 不另建資料庫、不另建 writer。
  module Verification
    KIND = "VerificationReceipt"
    SUBJECT_KIND = "PersonalMemoryCandidate"
    LINK_KIND = "MemorySupportLink"

    # 這些 check_id 是**契約規則的名字**，不是自由文字。
    CHECK_SUPPORT_MINIMUM = "SUPPORT_LINK_MINIMUM"
    CHECK_LINK_RESOLVES = "SUPPORT_LINK_RESOLVES"
    CHECK_LINK_TARGETS_SUBJECT = "SUPPORT_LINK_TARGETS_SUBJECT"
    CHECK_LINK_IDENTITY = "SUPPORT_LINK_IDENTITY_MATCHES"
    CHECK_SOURCE_REFS = "SOURCE_REFS_PRESENT"
    CHECK_ANCHOR_RESOLUTION = "ANCHOR_RESOLUTION_USABLE"

    # 更正的查核（SSP-293）。`correction_flow.steps` 把 VERIFY 排在
    # CORRECTION_PROPOSAL 之後，所以更正查的是**提案與它的證據**，
    # 不是原本那筆記憶的 support link。
    CHECK_CORRECTION_EVIDENCE_PRESENT = "CORRECTION_EVIDENCE_PRESENT"
    CHECK_CORRECTION_EVIDENCE_RESOLVES = "CORRECTION_EVIDENCE_RESOLVES"
    CHECK_CORRECTION_TARGET_RESOLVES = "CORRECTION_TARGET_RESOLVES"

    module_function

    # `anchor_resolution` 的禁止值從契約的 forbidden 字串讀出來，
    # **不在產品端重列**——契約改了這裡要跟著改，那是刻意的。
    def forbidden_anchor_resolutions(spec = Contract.spec)
      forbidden = spec.dig("personal_memory_resource_contracts", "resources",
                           LINK_KIND, "forbidden") || []
      entry = forbidden.grep(/anchor_resolution in /).first
      return [] if entry.nil?

      entry.sub(/.*anchor_resolution in /, "").split("/").map(&:strip).reject(&:empty?)
    end

    def minimum_support_links(spec = Contract.spec)
      spec.dig("personal_memory_resource_contracts", "resources", SUBJECT_KIND,
               "required_support", "minimum_support_link_refs") || 1
    end

    # 跑完所有 check，回傳 checks 陣列。
    #
    # `rows` 是**已經由 Runtime 讀出來的列**（Runtime 負責授權與 journal）；
    # 這個模組不自己碰 store，所以它可以被單獨測，也不可能繞過授權。
    def run_checks(candidate:, rows:, spec: Contract.spec)
      checks = []
      cid = candidate["candidate_id"]
      links = rows.select { |r| r[:kind] == LINK_KIND }
                  .map { |r| r[:resource] }
                  .select { |l| l.is_a?(Hash) }

      mine = links.select { |l| l["target_ref"] == cid }
      minimum = minimum_support_links(spec)

      checks << check(CHECK_SUPPORT_MINIMUM,
                      mine.size >= minimum,
                      "找到 #{mine.size} 條指向本 candidate 的 support link，契約要求至少 #{minimum} 條",
                      cid)

      # 沒有任何 link 時，後續逐條 check 無從執行——**不補一條假的 PASS**。
      # 空的 checks 會被 receipt 的 creation_gate 擋掉，所以這裡至少有上面那條。
      mine.each do |link|
        ref = link["link_id"]

        checks << check(CHECK_LINK_TARGETS_SUBJECT,
                        link["target_ref"] == cid,
                        "target_ref=#{link["target_ref"].inspect}", ref)

        checks << check(CHECK_LINK_IDENTITY,
                        link["tenant_id"] == candidate["tenant_id"] &&
                          link["employee_owner_ref"] == candidate["employee_owner_ref"],
                        "link tenant／owner 必須與 candidate 相同", ref)

        ev = link["evidence_ref"]
        sa = link["source_anchor_ref"]
        checks << check(CHECK_SOURCE_REFS,
                        nonempty?(ev) && nonempty?(sa),
                        "evidence_ref=#{present(ev)}／source_anchor_ref=#{present(sa)}", ref)

        res = link["anchor_resolution"]
        bad = forbidden_anchor_resolutions(spec)
        checks << check(CHECK_ANCHOR_RESOLUTION,
                        nonempty?(res) && !bad.include?(res),
                        "anchor_resolution=#{res.inspect}，契約禁止 #{bad.inspect}", ref)
      end

      checks
    end

    # 更正提案的查核。與 candidate 那組一樣**不讀模型的信心值**，
    # 查的是三件可解析的事實：證據非空、每一條都解析得到、target 還在。
    #
    # `resolver` 由 Runtime 注入（要讀檔案系統），與 candidate 那條同一支。
    def run_correction_checks(proposal:, rows:, resolver:)
      checks = []
      refs = Array(proposal["correction_evidence_refs"])

      checks << check(CHECK_CORRECTION_EVIDENCE_PRESENT,
                      !refs.empty?,
                      "更正證據 #{refs.size} 條（沒有證據的更正只是改口）",
                      proposal["proposal_id"])

      refs.each do |ref|
        ok, detail = resolver.call({ "evidence_ref" => ref })
        checks << check(CHECK_CORRECTION_EVIDENCE_RESOLVES, ok, detail, ref)
      end

      target_ref = proposal["target_record_ref"]
      target = rows.find { |r| r[:row_id] == target_ref && r[:kind] == "PersonalMemoryRecord" }
      checks << check(CHECK_CORRECTION_TARGET_RESOLVES,
                      !target.nil?,
                      target.nil? ? "target 記憶解析不到" : "target 記憶存在",
                      target_ref)

      checks
    end

    # 「evidence 真的在」這一條由呼叫端（Runtime）給 resolver，因為解析
    # RawEvidenceEnvelope 要讀檔案系統，不屬於這個純函式模組。
    def resolve_evidence_checks(candidate:, rows:, resolver:, spec: Contract.spec)
      cid = candidate["candidate_id"]
      rows.select { |r| r[:kind] == LINK_KIND }
          .map { |r| r[:resource] }
          .select { |l| l.is_a?(Hash) && l["target_ref"] == cid }
          .map do |link|
            # review NO_GO P1-5：原本只把 `evidence_ref` 交給 resolver，
            # 所以 SourceAnchor 永遠沒被解析。現在整個 link 傳下去，
            # 由 resolver 確認 evidence 與 anchor 指向同一份 envelope。
            ok, detail = resolver.call(link)
            check(CHECK_LINK_RESOLVES, ok, detail, link["evidence_ref"])
          end
    end

    # verification_status **由 checks 推導**，呼叫端不得提供（契約的
    # `status_derivation_rule` 與 `forbidden.caller_supplied_verification_status`）。
    def status_for(checks)
      return "FAIL" if checks.nil? || checks.empty?

      checks.all? { |c| c["outcome"] == "PASS" } ? "PASS" : "FAIL"
    end

    # receipt 的形狀問題。回 nil 代表沒問題。
    #
    # ## 這支能證明什麼、不能證明什麼（review 第 4 輪 Q3）
    #
    # 能：receipt 自我一致（status 與 checks 相符）、綁對 subject 與
    #     tenant／owner、欄位齊全。所以**畸形或張冠李戴的 receipt 擋得住**，
    #     即使它已經被持久化（舊版本或直接存取寫進去的列都算）。
    #
    # **不能：證明它是 runtime 簽發的。** 直接寫一張「subject、identity、
    # checks、status 全部自洽」的假 receipt 進 store，這支無從判斷。
    # 那是既有的「結構驗證不等於不可偽造」限制——與 interview／acceptance
    # 的定位一致：**可稽核，不是不可偽造**。
    #
    # 所以任何文件都不得宣稱持久化的 receipt 不可偽造。要做到那件事需要
    # 簽章或一個模型寫不進去的通道，都不在目前範圍。
    #
    # 這支是**消費端要用的解析**，不是 present?——A3 明定
    # 「receipt 要存在、subject == candidate、owner／tenant 相符、未被重放」。
    def receipt_problem(receipt, candidate: nil)
      return "receipt 不是 map" unless receipt.is_a?(Hash)

      %w[receipt_id tenant_id employee_owner_ref subject_candidate_ref
         verification_status checks issued_by issued_at].each do |f|
        return "receipt 缺 #{f}" if receipt[f].nil?
      end

      checks = receipt["checks"]
      return "checks 必須是非空陣列" unless checks.is_a?(Array) && !checks.empty?

      checks.each_with_index do |c, i|
        return "checks[#{i}] 不是 map" unless c.is_a?(Hash)

        %w[check_id outcome detail resolved_ref].each do |f|
          return "checks[#{i}] 缺 #{f}" unless nonempty?(c[f])
        end
        unless %w[PASS FAIL].include?(c["outcome"])
          return "checks[#{i}].outcome 只能是 PASS／FAIL"
        end
      end

      derived = status_for(checks)
      unless receipt["verification_status"] == derived
        return "verification_status=#{receipt["verification_status"].inspect} " \
               "與自己的 checks 推導出的 #{derived.inspect} 不一致"
      end

      unless candidate.nil?
        # **防重放**：receipt 必須是為這一筆 candidate 發的。
        unless receipt["subject_candidate_ref"] == candidate["candidate_id"]
          return "receipt 的 subject_candidate_ref=#{receipt["subject_candidate_ref"].inspect} " \
                 "不是本 candidate #{candidate["candidate_id"].inspect}（重放）"
        end
        unless receipt["tenant_id"] == candidate["tenant_id"] &&
               receipt["employee_owner_ref"] == candidate["employee_owner_ref"]
          return "receipt 的 tenant／owner 與 candidate 不符"
        end
      end

      nil
    end

    def check(id, ok, detail, resolved_ref)
      { "check_id" => id,
        "outcome" => ok ? "PASS" : "FAIL",
        "detail" => detail.to_s,
        "resolved_ref" => resolved_ref.to_s.empty? ? "(none)" : resolved_ref.to_s }
    end

    def nonempty?(v) = v.is_a?(String) && !v.strip.empty?
    def present(v) = nonempty?(v) ? "有" : "缺"
  end
end
