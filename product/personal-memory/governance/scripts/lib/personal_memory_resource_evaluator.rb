# frozen_string_literal: true
#
# Personal Memory resource evaluator —— 由
# validate_personal_memory_resource_contract.rb（既有）與 EMEM-11 切片 1 的
# validate_personal_memory_runtime_contract.rb 共用的單一實作。
#
# 抽取原因（EMEM-11 切片 1 repair-02，P1-3 後半）：runtime 原本只檢查 row 的
# resource「required_fields 路徑存在、forbidden 當成欄位名、id 對得上」，
# 並沒有真的消費既有 Candidate/Record 契約——於是 support_link_refs 為空、
# verification/acceptance 塞任意字串的 row 仍然 PASS，而同一份 resource 交給
# 既有契約會失敗。修法不是在 runtime 補寫 lifecycle／support／acceptance 檢查
# （那就是第二份實作），而是把既有 evaluator 抽成這支共用 helper。
#
# runtime 消費它的方式是真組合而非形式呼叫：indexes 由 runtime **自己 store
# 裡已寫入的列**建出來，所以 support_link_refs 必須解析到同一個 store 裡真的
# 存在、且 target_ref 指回本列的 MemorySupportLink。
#
# 抽取原則：**行為逐字不變**。函式本體、檢查順序、訊息文字全部原封搬移，
# 只加上 module 外殼。既有 validator 的 fixture 套組即為 golden test。
module PersonalMemoryResourceEvaluator
  EXPECTED_CANDIDATE_STATUSES = %w[
    PROPOSED
    NEEDS_VERIFICATION
    VERIFIED
    ACCEPTANCE_REQUESTED
    ACCEPTED_FOR_RECORD
    REJECTED
    BLOCKED
    SUPERSEDED
  ].freeze
  EXPECTED_RECORD_STATUSES = %w[
    ACTIVE
    SUPERSEDED
    INVALIDATED
    ARCHIVED
  ].freeze

  module_function

  def has_path?(payload, path)
    value = path.split(".").reduce(payload) do |cursor, key|
      return false unless cursor.is_a?(Hash) && cursor.key?(key)

      cursor[key]
    end
    !value.nil?
  end

  def assert_required_paths(payload, paths, failures, label)
    paths.each do |path|
      assert(has_path?(payload, path), "#{label} 缺 required field #{path}", failures)
    end
  end

  def enum_from(spec, *path)
    spec.dig(*path).to_a
  end

  def collect_resource_entries(resource_cases)
    resource_cases.flat_map do |test_case|
      entries = [[test_case.fetch("resource_type"), test_case.fetch("resource"), test_case.fetch("case_id")]]
      test_case.fetch("related_resources", []).each do |related|
        entries << [related.fetch("resource_type"), related.fetch("resource"), "#{test_case.fetch("case_id")}:related"]
      end
      entries
    end
  end

  # `required_fields` 或 `required_fields_ref`（點路徑）二選一。
  # 兩個都沒有、或 ref 解析不到 → raise，不得靜默當成「沒有必填欄位」
  # （那會讓整個 resource 失去欄位檢查而且全綠）。
  def required_fields_of(spec, contract)
    direct = contract["required_fields"]
    return direct if direct.is_a?(Array)

    ref = contract["required_fields_ref"]
    raise "resource contract 既無 required_fields 也無 required_fields_ref" if ref.nil?

    fields = ref.split(".").reduce(spec) { |node, key| node.is_a?(Hash) ? node[key] : nil }
    raise "required_fields_ref 解析不到：#{ref}" unless fields.is_a?(Array)

    fields
  end

  def resource_id_for(type, resource)
    case type
    when "PersonalMemoryCandidate"
      resource["candidate_id"]
    when "PersonalMemoryRecord"
      resource["record_id"]
    when "MemorySupportLink"
      resource["link_id"]
    when "MemoryConflictSet"
      resource["set_id"]
    when "VerificationReceipt"
      resource["receipt_id"]
    when "AcceptanceReceipt"
      resource["acceptance_ref"]
    when "MemoryCorrectionProposal"
      resource["proposal_id"]
    when "MemorySupersessionReceipt"
      resource["receipt_id"]
    end
  end

  def build_indexes(resource_cases)
    indexes = {
      support_links: {},
      resources: {}
    }

    collect_resource_entries(resource_cases).each do |type, resource, case_id|
      resource_id = resource_id_for(type, resource)
      next unless present?(resource_id)

      indexes[:resources][resource_id] = { type: type, resource: resource, case_id: case_id }
      indexes[:support_links][resource_id] = resource if type == "MemorySupportLink"
    end

    indexes
  end

  def allowed_anchor_profiles(common_vocab)
    common_vocab.dig("source_anchor_profiles", "phase_1").to_a
  end

  def personal_memory_target_ref?(value)
    allowed_resource_ref?(value, "candidate") || allowed_resource_ref?(value, "record")
  end

  def validate_lifecycle_transition(contract, resource, status_field, failures, label)
    transition = resource["lifecycle_transition"]
    return unless transition.is_a?(Hash)

    from_status = transition["from"]
    to_status = transition["to"]
    allowed = contract.dig("lifecycle", "allowed_transitions", from_status).to_a
    assert(resource[status_field] == from_status, "#{label} lifecycle_transition.from 必須等於目前 status", failures)
    assert(allowed.include?(to_status), "#{label} lifecycle_transition #{from_status}->#{to_status} 不允許", failures)
  end

  def validate_support_link_contract(spec, common_vocab, resource, failures, label)
    contracts = spec.fetch("personal_memory_resource_contracts")
    contract = contracts.fetch("resources").fetch("MemorySupportLink")
    assert_required_paths(resource, contract.fetch("required_fields"), failures, label)
    assert(allowed_resource_ref?(resource["link_id"], "support-link"), "#{label} link_id 必須使用 support-link urn", failures)
    assert(personal_memory_target_ref?(resource["target_ref"]), "#{label} target_ref 必須指向 PersonalMemoryCandidate 或 PersonalMemoryRecord", failures)
    assert(resource["evidence_ref"].is_a?(String) && resource["evidence_ref"].start_with?("urn:omos:evidence:"), "#{label} evidence_ref 必須指向 Evidence", failures)
    assert(resource["source_anchor_ref"].is_a?(String) && resource["source_anchor_ref"].start_with?("urn:omos:source-anchor:"), "#{label} source_anchor_ref 必須指向 SourceAnchor", failures)
    assert(allowed_anchor_profiles(common_vocab).include?(resource["source_anchor_profile"]), "#{label} source_anchor_profile 未准入", failures)
    assert(resource["model_summary_only"] != true, "#{label} 不得只靠 model summary", failures)
    allowed_relations = enum_from(spec, "personal_memory_resource_contracts", "enums", "support_relation")
    assert(allowed_relations.include?(resource["relation"]), "#{label} relation 不合法", failures)
    allowed_resolutions = enum_from(spec, "personal_memory_resource_contracts", "enums", "allowed_anchor_resolution_for_support")
    assert(allowed_resolutions.include?(resource["anchor_resolution"]), "#{label} anchor_resolution 不可作為 support", failures)
    if present?(resource["target_employee_owner_ref"]) && resource["target_employee_owner_ref"] != resource["employee_owner_ref"]
      assert(present?(resource["permission_intersection_ref"]), "#{label} 跨 employee owner 必須有 permission_intersection_ref", failures)
    end
  end

  def validate_support_refs(spec, common_vocab, indexes, resource, resource_id, failures, label)
    resource["support_link_refs"].to_a.each do |support_ref|
      support_link = indexes.fetch(:support_links).fetch(support_ref, nil)
      assert(!support_link.nil?, "#{label} support_link_ref #{support_ref} 無法解析", failures)
      next if support_link.nil?

      link_failures = []
      validate_support_link_contract(spec, common_vocab, support_link, link_failures, "MemorySupportLink #{support_ref}")
      link_failures.each { |failure| failures << failure }
      assert(support_link["target_ref"] == resource_id, "#{label} support_link_ref #{support_ref} target_ref 必須等於被支持資源 id", failures)
    end
  end

  def validate_conflict_member_refs(indexes, resource, failures)
    member_refs = resource["member_memory_refs"].to_a
    member_owner_refs = resource["member_owner_refs"].to_a
    parsed_member_owners = []

    assert(member_owner_refs.size == member_refs.size, "MemoryConflictSet member_owner_refs 必須逐一對齊 member_memory_refs", failures)

    member_refs.each_with_index do |member_ref, index|
      assert(member_ref != resource["set_id"], "MemoryConflictSet member_memory_refs 不得指向自身", failures)
      entry = indexes.fetch(:resources).fetch(member_ref, nil)
      assert(!entry.nil?, "MemoryConflictSet member_memory_ref #{member_ref} 無法解析", failures)
      next if entry.nil?

      assert(%w[PersonalMemoryCandidate PersonalMemoryRecord].include?(entry.fetch(:type)), "MemoryConflictSet member_memory_ref #{member_ref} 必須是 Candidate 或 Record", failures)
      parsed_owner = entry.fetch(:resource)["employee_owner_ref"]
      parsed_member_owners << parsed_owner if present?(parsed_owner)
      expected_owner = member_owner_refs[index]
      assert(present?(parsed_owner), "MemoryConflictSet member_memory_ref #{member_ref} 缺 employee_owner_ref", failures)
      assert(expected_owner == parsed_owner, "MemoryConflictSet member_owner_refs[#{index}] 必須等於解析 member owner", failures)
    end

    crosses_owner = parsed_member_owners.any? { |owner_ref| owner_ref != resource["employee_owner_ref"] }
    assert(!crosses_owner || present?(resource["permission_intersection_ref"]), "MemoryConflictSet 跨 employee owner 必須有 permission_intersection_ref", failures)
  end

  def validate_conflict_support_refs(spec, common_vocab, indexes, resource, failures)
    member_refs = resource["member_memory_refs"].to_a
    assert(!resource["support_link_refs"].to_a.empty?, "MemoryConflictSet 必須至少有一個 support_link_ref", failures)

    resource["support_link_refs"].to_a.each do |support_ref|
      assert(support_ref != resource["set_id"], "MemoryConflictSet support_link_refs 不得指向自身", failures)
      support_link = indexes.fetch(:support_links).fetch(support_ref, nil)
      assert(!support_link.nil?, "MemoryConflictSet support_link_ref #{support_ref} 無法解析", failures)
      next if support_link.nil?

      link_failures = []
      validate_support_link_contract(spec, common_vocab, support_link, link_failures, "MemorySupportLink #{support_ref}")
      link_failures.each { |failure| failures << failure }
      assert(member_refs.include?(support_link["target_ref"]), "MemoryConflictSet support_link_ref #{support_ref} target_ref 必須指向集合 member", failures)
      assert(support_link["relation"] == "CONTRADICTS", "MemoryConflictSet support_link_ref #{support_ref} relation 必須是 CONTRADICTS", failures)

      member_entry = indexes.fetch(:resources).fetch(support_link["target_ref"], nil)
      next if member_entry.nil?

      member_owner = member_entry.fetch(:resource)["employee_owner_ref"]
      assert(support_link["target_employee_owner_ref"] == member_owner, "MemoryConflictSet support_link_ref #{support_ref} target_employee_owner_ref 必須等於 member owner", failures)
    end
  end

  def resource_failures(spec, common_vocab, indexes, test_case)
    failures = []
    type = test_case.fetch("resource_type")
    resource = test_case.fetch("resource")
    contracts = spec.fetch("personal_memory_resource_contracts")
    contract = contracts.fetch("resources").fetch(type)
    # 有些 resource 的欄位清單是**指向別處**的（`required_fields_ref`），
    # 因為那份清單的真正主人在另一個 contract 區塊——例如更正流程的兩個
    # resource，欄位由 `correction_flow.contract.*` 定義。
    # 在這裡解析那個 ref，而不是把清單複製一份過來：複製就會漂移。
    assert_required_paths(resource, required_fields_of(spec, contract), failures, type)

    allowed_kinds = spec.fetch("memory_kinds_phase_1")
    transient_kinds = spec.fetch("not_long_lived_memory_by_default")

    case type
    when "PersonalMemoryCandidate"
      candidate_id = resource["candidate_id"]
      support_refs = resource["support_link_refs"].to_a
      governance = resource.fetch("governance", {})

      assert(allowed_resource_ref?(candidate_id, "candidate"), "PersonalMemoryCandidate candidate_id 必須使用 candidate urn", failures)
      assert(allowed_kinds.include?(resource["memory_kind"]), "PersonalMemoryCandidate memory_kind 不在 phase-1 durable kinds", failures)
      assert(!transient_kinds.include?(resource["memory_kind"]), "PersonalMemoryCandidate 不得使用 transient memory kind", failures)
      assert(!support_refs.empty?, "PersonalMemoryCandidate 必須至少有一個 support_link_ref", failures)
      validate_support_refs(spec, common_vocab, indexes, resource, candidate_id, failures, "PersonalMemoryCandidate")
      validate_row_governance_derivation(spec, resource, failures, "PersonalMemoryCandidate")
      assert(!resource.key?("record_id"), "PersonalMemoryCandidate 不得帶 record_id", failures)
      assert(resource["resource_kind"] != "PERSONAL_MEMORY_RECORD", "PersonalMemoryCandidate 不得宣告成 PersonalMemoryRecord", failures)
      assert(EXPECTED_CANDIDATE_STATUSES.include?(resource["candidate_status"]), "PersonalMemoryCandidate candidate_status 不合法", failures)
      validate_lifecycle_transition(contract, resource, "candidate_status", failures, "PersonalMemoryCandidate")
      if resource["candidate_status"] == "ACCEPTED_FOR_RECORD" || governance["acceptance_status"] == "ACCEPTED"
        assert(governance["verification_status"] == "PASS", "Candidate acceptance 必須有 verification PASS", failures)
        assert(present?(governance["verification_receipt_ref"]), "Candidate acceptance 必須有 verification_receipt_ref", failures)
        assert(present?(governance["personal_acceptance_ref"]), "Candidate acceptance 必須有 personal_acceptance_ref", failures)
      else
        assert(governance["acceptance_status"] != "ACCEPTED", "未形成 record 的 Candidate 不得是 ACCEPTED", failures)
      end
    when "PersonalMemoryRecord"
      record_id = resource["record_id"]
      origin_candidate_ref = resource["origin_candidate_ref"]
      governance = resource.fetch("governance", {})
      candidate_snapshot = resource.fetch("candidate_snapshot", {})

      assert(allowed_resource_ref?(record_id, "record"), "PersonalMemoryRecord record_id 必須使用 record urn", failures)
      assert(origin_candidate_ref != record_id, "PersonalMemoryRecord record_id 不得等於 origin_candidate_ref", failures)
      assert(allowed_resource_ref?(origin_candidate_ref, "candidate"), "PersonalMemoryRecord origin_candidate_ref 必須指向 candidate", failures)
      assert(allowed_kinds.include?(resource["memory_kind"]), "PersonalMemoryRecord memory_kind 不在 phase-1 durable kinds", failures)
      assert(!transient_kinds.include?(resource["memory_kind"]), "PersonalMemoryRecord 不得使用 transient memory kind", failures)
      assert(!resource["support_link_refs"].to_a.empty?, "PersonalMemoryRecord 必須至少有一個 support_link_ref", failures)
      validate_support_refs(spec, common_vocab, indexes, resource, record_id, failures, "PersonalMemoryRecord")
      assert(governance["verification_status"] == "PASS", "PersonalMemoryRecord verification_status 必須是 PASS", failures)
      assert(governance["acceptance_status"] == "ACCEPTED", "PersonalMemoryRecord acceptance_status 必須是 ACCEPTED", failures)
      assert(present?(governance["verification_receipt_ref"]), "PersonalMemoryRecord 必須有 verification_receipt_ref", failures)
      assert(present?(governance["personal_acceptance_ref"]), "PersonalMemoryRecord 必須有 personal_acceptance_ref", failures)
      assert(present?(governance["acl_ref"]), "PersonalMemoryRecord 必須有 acl_ref", failures)
      assert(present?(governance["freshness"]), "PersonalMemoryRecord 必須有 freshness", failures)
      assert(present?(governance["retention_state"]), "PersonalMemoryRecord 必須有 retention_state", failures)
      assert(candidate_snapshot["candidate_status"] == "ACCEPTED_FOR_RECORD", "PersonalMemoryRecord 必須來自 ACCEPTED_FOR_RECORD candidate", failures)
      assert(candidate_snapshot["verification_status"] == "PASS", "PersonalMemoryRecord candidate_snapshot verification 必須 PASS", failures)
      assert(candidate_snapshot["acceptance_status"] == "ACCEPTED", "PersonalMemoryRecord candidate_snapshot acceptance 必須 ACCEPTED", failures)
      assert(EXPECTED_RECORD_STATUSES.include?(resource["record_status"]), "PersonalMemoryRecord record_status 不合法", failures)
      validate_row_governance_derivation(spec, resource, failures, "PersonalMemoryRecord")
            validate_lifecycle_transition(contract, resource, "record_status", failures, "PersonalMemoryRecord")
    when "MemorySupportLink"
      validate_support_link_contract(spec, common_vocab, resource, failures, "MemorySupportLink")
    when "MemoryConflictSet"
      assert(allowed_resource_ref?(resource["set_id"], "conflict-set"), "MemoryConflictSet set_id 必須使用 conflict-set urn", failures)
      assert(resource["member_memory_refs"].to_a.size >= 2, "MemoryConflictSet 至少需要兩個 member_memory_refs", failures)
      contract.fetch("forbidden_fields").each do |field|
        assert(!resource.key?(field), "MemoryConflictSet 不得自行設定 #{field}", failures)
      end
      assert(resource["canonical_writer_authority"] != true, "MemoryConflictSet 不取得 canonical writer authority", failures)
      assert(resource["grants_acceptance_authority"] != true, "MemoryConflictSet 不取得 acceptance authority", failures)
      validate_conflict_member_refs(indexes, resource, failures)
      validate_conflict_support_refs(spec, common_vocab, indexes, resource, failures)
      allowed_resolution_statuses = enum_from(spec, "personal_memory_resource_contracts", "enums", "conflict_resolution_status")
      assert(allowed_resolution_statuses.include?(resource["resolution_status"]), "MemoryConflictSet resolution_status 不合法", failures)
    when "VerificationReceipt"
      validate_verification_receipt(spec, indexes, resource, failures)
    when "AcceptanceReceipt"
      validate_acceptance_receipt(spec, indexes, resource, failures)
    when "MemoryCorrectionProposal"
      validate_correction_proposal(spec, indexes, resource, failures)
    when "MemorySupersessionReceipt"
      validate_supersession_receipt(spec, indexes, resource, failures)
    else
      assert(false, "未知 resource_type #{type}", failures)
    end

    failures
  end

  # governance 的配對必須由 applicability.scope_mode 推導。
  #
  # 契約的 `ownership_visibility_contract.row_governance_derivation`：
  # 列不得各自選 ownership_mode 與 visibility_scope，兩者由 scope_mode 經
  # mode_definitions 推導——那是唯一宣告配對的地方。
  #
  # 這條**只對新寫入生效**：evaluator 只驗 test_case，不重驗既有列，
  # 而 store 是 append-only、in_place_record_overwrite 又是 forbidden，
  # 所以推導規則之前寫入的列原封不動留著（legacy_rows_rule）。
  def validate_row_governance_derivation(spec, resource, failures, label)
    scope_mode = resource.dig("applicability", "scope_mode")
    modes = spec.fetch("ownership_visibility_contract").fetch("mode_definitions")
    mode = modes[scope_mode]
    assert(!mode.nil?,
           "#{label} applicability.scope_mode=#{scope_mode.inspect} 不在 " \
           "mode_definitions（#{modes.keys.inspect}）內", failures)
    return if mode.nil?

    governance = resource.fetch("governance", {})
    assert(governance["ownership_mode"] == mode.fetch("ownership_mode"),
           "#{label} governance.ownership_mode=#{governance["ownership_mode"].inspect} " \
           "必須等於 #{scope_mode} 依契約推導的 #{mode.fetch("ownership_mode").inspect}" \
           "（不得各自選）", failures)
    assert(governance["visibility_scope"] == mode.fetch("visibility_scope"),
           "#{label} governance.visibility_scope=#{governance["visibility_scope"].inspect} " \
           "必須等於 #{scope_mode} 依契約推導的 #{mode.fetch("visibility_scope").inspect}" \
           "（那個欄位裝的不該是 mode 的名字）", failures)
  end

  # --- 更正流程（SSP-293 correction_flow）------------------------------

  def correction_kinds(spec) = spec.fetch("correction_flow").fetch("contract").fetch("correction_kinds")

  # MemoryCorrectionProposal。
  #
  # 兩條承重的判定：target 必須解析到**自己的**那一筆 Record；
  # correction_evidence_refs 必須非空。「ref 形狀合法」不等於「有東西支撐
  # 這次更正」——那是 VerificationReceipt 已經記錄過的同一類缺陷。
  def validate_correction_proposal(spec, indexes, resource, failures)
    type = "MemoryCorrectionProposal"
    assert(allowed_resource_ref?(resource["proposal_id"], "correction-proposal"),
           "#{type} proposal_id 必須是 urn:omos:personal-memory:correction-proposal:<uuid>",
           failures)

    kinds = correction_kinds(spec)
    assert(kinds.key?(resource["correction_kind"]),
           "#{type} correction_kind=#{resource["correction_kind"].inspect} 不在 " \
           "correction_flow 的 #{kinds.keys.inspect} 內", failures)

    evidence = resource["correction_evidence_refs"]
    assert(evidence.is_a?(Array) && !evidence.empty?,
           "#{type} correction_evidence_refs 必須是非空陣列——沒有證據的更正" \
           "只是改口，不是更正", failures)

    target_ref = resource["target_record_ref"]
    target = indexes[:resources][target_ref]
    if target.nil?
      assert(false, "#{type} target_record_ref 解析不到任何已存在的資源", failures)
    else
      assert(target[:type] == "PersonalMemoryRecord",
             "#{type} target_record_ref 必須指向 PersonalMemoryRecord，" \
             "實際是 #{target[:type]}", failures)
      record = target[:resource] || {}
      assert(record["tenant_id"] == resource["tenant_id"],
             "#{type} tenant_id 與 target record 不符", failures)
      assert(record["employee_owner_ref"] == resource["employee_owner_ref"],
             "#{type} employee_owner_ref 與 target record 不符（不得更正別人的記憶）",
             failures)
    end
  end

  # MemorySupersessionReceipt。
  #
  # 最重要的三條：
  #   ① resulting_record_status 由 correction_kind 經契約的映射推導，
  #      不收呼叫端的值——與 VerificationReceipt 的 status 同一個道理
  #   ② gate：查核必須 PASS，而且 verification_receipt_ref ＋
  #      personal_acceptance_ref 都要解析得到（skip_verification／
  #      skip_acceptance 是契約明列的 forbidden）
  #   ③ old_record_ref 永遠要有——那是 history_erasure 可被檢查的依據
  def validate_supersession_receipt(spec, indexes, resource, failures)
    type = "MemorySupersessionReceipt"
    flow = spec.fetch("correction_flow").fetch("contract")
    kinds = correction_kinds(spec)

    assert(allowed_resource_ref?(resource["receipt_id"], "supersession-receipt"),
           "#{type} receipt_id 必須是 urn:omos:personal-memory:supersession-receipt:<uuid>",
           failures)

    kind = resource["correction_kind"]
    assert(kinds.key?(kind),
           "#{type} correction_kind=#{kind.inspect} 不在 #{kinds.keys.inspect} 內", failures)

    if kinds.key?(kind)
      expected = kinds.fetch(kind)
      assert(resource["resulting_record_status"] == expected,
             "#{type} resulting_record_status=#{resource["resulting_record_status"].inspect} " \
             "與 #{kind} 依契約映射出的 #{expected.inspect} 不一致" \
             "（狀態不得由呼叫端自報）", failures)
    end

    assert(present?(resource["old_record_ref"]),
           "#{type} 必須永遠保有 old_record_ref——那是 history_erasure 的反證",
           failures)
    assert(resource["old_record_ref"] == resource["target_record_ref"],
           "#{type} old_record_ref 必須等於 target_record_ref", failures)

    # SUPERSEDE 必須指名一筆**不同的**新記錄。
    if kind == "SUPERSEDE"
      assert(flow.fetch("supersede_requires_new_record_ref") == true,
             "#{type} 契約的 supersede_requires_new_record_ref 必須為 true", failures)
      new_ref = resource["new_record_ref"]
      assert(present?(new_ref), "#{type} SUPERSEDE 必須指名 new_record_ref", failures)
      assert(new_ref != resource["old_record_ref"],
             "#{type} new_record_ref 不得與 old_record_ref 相同", failures)
      resolved_new = indexes[:resources][new_ref]
      assert(!resolved_new.nil? && resolved_new[:type] == "PersonalMemoryRecord",
             "#{type} new_record_ref 必須解析到一筆 PersonalMemoryRecord", failures)
    else
      assert(!resource.key?("new_record_ref"),
             "#{type} 只有 SUPERSEDE 才帶 new_record_ref", failures)
    end

    # gate：查核 PASS ＋ 兩個 ref 都要解析得到。
    gate = flow.fetch("gate")
    assert(resource["verification_status"] == gate.fetch("verification_status_must_be"),
           "#{type} verification_status 必須是 " \
           "#{gate.fetch("verification_status_must_be")}（skip_verification 是 forbidden）",
           failures)

    proposal = indexes[:resources][resource["origin_proposal_ref"]]
    if proposal.nil?
      assert(false, "#{type} origin_proposal_ref 解析不到任何已存在的資源", failures)
    else
      assert(proposal[:type] == "MemoryCorrectionProposal",
             "#{type} origin_proposal_ref 必須指向 MemoryCorrectionProposal，" \
             "實際是 #{proposal[:type]}", failures)
      p_res = proposal[:resource] || {}
      assert(p_res["target_record_ref"] == resource["target_record_ref"],
             "#{type} 與它的 proposal 指的不是同一筆 record（重放）", failures)
      assert(p_res["correction_kind"] == kind,
             "#{type} correction_kind 與 proposal 宣告的不一致", failures)
    end

    gate.fetch("requires").each do |field|
      ref = resource[field]
      assert(present?(ref), "#{type} gate 要求 #{field}", failures)
      next unless present?(ref)

      resolved = indexes[:resources][ref]
      assert(!resolved.nil?,
             "#{type} #{field} 解析不到——present? 不等於存在", failures)
    end
  end

  # VerificationReceipt（Owner 裁決 2026-10-05「選 A」的查核那一刀）。
  #
  # 這裡**最重要的一條是 status 與 checks 的一致性**。通用的
  # `assert_required_paths` 只看欄位在不在，所以一張「verification_status=PASS
  # 加一條假的 PASS check」的 receipt 可以通過所有欄位檢查——那正是契約的
  # `forbidden.caller_supplied_verification_status` 與 `status_derivation_rule`
  # 要擋的 nominal receipt。契約把 status 定義成 checks 的函數，這支就把那個
  # 函數算出來比對。
  def validate_verification_receipt(spec, indexes, resource, failures)
    type = "VerificationReceipt"
    assert(allowed_resource_ref?(resource["receipt_id"], "verification-receipt"),
           "#{type} receipt_id 必須是 urn:omos:personal-memory:verification-receipt:<uuid>", failures)

    allowed_status = enum_from(spec, "personal_memory_resource_contracts", "enums",
                               "verification_status")
    assert(allowed_status.include?(resource["verification_status"]),
           "#{type} verification_status 不在契約列舉內", failures)

    checks = resource["checks"]
    assert(checks.is_a?(Array) && !checks.empty?,
           "#{type} checks 必須是非空陣列（空的 checks 等於沒有任何查核紀錄）", failures)

    if checks.is_a?(Array) && !checks.empty?
      checks.each_with_index do |check, index|
        unless check.is_a?(Hash)
          assert(false, "#{type} checks[#{index}] 必須是物件", failures)
          next
        end

        %w[check_id outcome detail resolved_ref].each do |field|
          assert(present?(check[field]), "#{type} checks[#{index}] 缺 #{field}", failures)
        end
        assert(%w[PASS FAIL].include?(check["outcome"]),
               "#{type} checks[#{index}].outcome 只能是 PASS／FAIL", failures)
      end

      # status 是 checks 的函數，不是獨立欄位。
      derived = checks.all? { |check| check.is_a?(Hash) && check["outcome"] == "PASS" } ? "PASS" : "FAIL"
      assert(resource["verification_status"] == derived,
             "#{type} verification_status=#{resource["verification_status"].inspect} 與自己的 " \
             "checks 推導出的 #{derived.inspect} 不一致（status 不得由呼叫端自報）", failures)
    end

    # subject 必須解析得到，而且 tenant／owner 相符——這是防重放，
    # 不是 present? 檢查。
    subject_ref = resource["subject_candidate_ref"]
    subject = indexes[:resources][subject_ref]
    # 封閉的兩種 subject，從契約讀：candidate（升格前的查核）或
    # correction proposal（更正的查核——correction_flow.steps 把 VERIFY 排在
    # CORRECTION_PROPOSAL 之後，所以更正查的是提案與它的證據）。
    allowed_subjects = spec.fetch("personal_memory_resource_contracts")
                           .fetch("resources").fetch(type)
                           .fetch("subject_allowed_kinds")
    if subject.nil?
      assert(false, "#{type} subject_candidate_ref 解析不到任何已存在的資源", failures)
    else
      assert(allowed_subjects.include?(subject[:type]),
             "#{type} subject_candidate_ref 必須指向 #{allowed_subjects.join("／")}，" \
             "實際是 #{subject[:type]}", failures)
      candidate = subject[:resource] || {}
      assert(candidate["tenant_id"] == resource["tenant_id"],
             "#{type} tenant_id 與 subject 不符", failures)
      assert(candidate["employee_owner_ref"] == resource["employee_owner_ref"],
             "#{type} employee_owner_ref 與 subject 不符", failures)
    end

    # 契約的 forbidden：模型信心值不得充當查核（core_invariant
    # MODEL_CONFIDENCE_NE_VERIFICATION）。
    %w[model_confidence confidence model_score].each do |field|
      assert(!resource.key?(field),
             "#{type} 不得帶 #{field}：模型信心值不是查核", failures)
    end
  end

  # AcceptanceReceipt（Owner 裁決 2026-10-05「選 A」的確認那一刀）。
  #
  # 這支守的是 Owner 那三句話裡最硬的一條：**「開始回顧」「保存問答」
  # 「完成關帳」都不等於同意升格。** 做法不是去偵測那些事件有沒有被誤用，
  # 而是要求 receipt 自己帶齊「問了什麼、誰答的、答了什麼、對應哪一筆、
  # 依據哪張查核憑證」——那五件事湊不出來，就產生不了 receipt。
  #
  # decided_by 必須是 USER：這個欄位是「模型決定要記住」與「員工同意記住」
  # 之間唯一的分界線。
  def validate_acceptance_receipt(spec, indexes, resource, failures)
    type = "AcceptanceReceipt"
    contract = spec.fetch("personal_memory_resource_contracts")
                   .fetch("resources").fetch(type)

    assert(allowed_resource_ref?(resource["acceptance_ref"], "acceptance-receipt"),
           "#{type} acceptance_ref 必須是 urn:omos:personal-memory:acceptance-receipt:<uuid>",
           failures)

    assert(resource["decided_by"] == "USER",
           "#{type} decided_by 必須是 USER，收到 #{resource["decided_by"].inspect}" \
           "（AI 不得代替使用者同意）", failures)

    assert(contract.fetch("decision_allowed").include?(resource["decision"]),
           "#{type} decision=#{resource["decision"].inspect} 不在契約列舉內", failures)

    %w[question answer].each do |field|
      assert(present?(resource[field]), "#{type} #{field} 必須是非空字串", failures)
    end

    subject_ref = resource["subject_candidate_ref"]
    subject = indexes[:resources][subject_ref]
    # 允許的 subject 是**封閉的兩種**，從契約讀：candidate（升格）或
    # correction proposal（更正，因為 correction_flow 的 gate 要求
    # personal_acceptance_ref）。不得放寬成「任意 resource」——那會讓為某一種
    # 決定留的同意被當成另一種決定的同意。
    allowed_subjects = contract.fetch("subject_allowed_kinds")
    if subject.nil?
      assert(false, "#{type} subject_candidate_ref 解析不到任何已存在的資源", failures)
    else
      assert(allowed_subjects.include?(subject[:type]),
             "#{type} subject_candidate_ref 必須指向 #{allowed_subjects.join("／")}，" \
             "實際是 #{subject[:type]}", failures)
      candidate = subject[:resource] || {}
      assert(candidate["tenant_id"] == resource["tenant_id"],
             "#{type} tenant_id 與 subject candidate 不符", failures)
      assert(candidate["employee_owner_ref"] == resource["employee_owner_ref"],
             "#{type} employee_owner_ref 與 subject candidate 不符", failures)
      # 逐筆同意：問句必須指名這一筆。一句通用問話加一個「好」，
      # 可以被記到任何一筆上——那就不是逐筆了。
      assert(resource["question"].to_s.include?(subject_ref.to_s),
             "#{type} question 必須指名 subject candidate，否則無法證明使用者" \
             "同意的是哪一筆", failures)
    end

    # 查核憑證必須解析得到、是同一筆的、而且 PASS。
    vref = resource["verification_receipt_ref"]
    verification = indexes[:resources][vref]
    if verification.nil?
      assert(false, "#{type} verification_receipt_ref 解析不到任何已存在的資源", failures)
    else
      assert(verification[:type] == "VerificationReceipt",
             "#{type} verification_receipt_ref 必須指向 VerificationReceipt，" \
             "實際是 #{verification[:type]}", failures)
      vr = verification[:resource] || {}
      assert(vr["subject_candidate_ref"] == subject_ref,
             "#{type} 引用的查核憑證是為另一筆 candidate 發的（重放）", failures)
      assert(vr["verification_status"] == "PASS",
             "#{type} 引用的查核憑證不是 PASS，不得據以同意升格", failures)
    end
  end

  def evaluate_resource_case(spec, common_vocab, indexes, test_case)
    resource_failures(spec, common_vocab, indexes, test_case).empty? ? "allow" : "deny"
  end
end
