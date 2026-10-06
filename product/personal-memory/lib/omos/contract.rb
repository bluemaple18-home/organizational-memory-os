# frozen_string_literal: true
#
# 產品與既有契約／共用 evaluator 的橋接層。
#
# 這一層存在的唯一理由，就是 Owner 選 Ruby 的理由：**直接重用 scripts/lib 底下
# 已經過三輪 review 的治理 evaluator**，不在產品端新寫第二套治理邏輯，也不做
# 跨語言橋接。
#
# 治理檔（2 份 spec ＋ 7 支共用 evaluator）的來源解析（Slice A）：
#
#   1. artifact 自己帶的 governance/ ——**已安裝的 artifact 走這條**。
#      只要該目錄存在，就**只**用它；缺檔或壞檔一律 fail closed，
#      **不得**回頭去找 repo。否則一份壞掉的 package 會靜默退化成
#      「用 repo 的治理跑起來」，那正是最危險的假成功。
#   2. repo 內的原始位置 —— 只有在 governance/ **完全不存在**時才使用，
#      也就是直接從 repo checkout 執行的開發／測試情境。
#
# 這不是「讓使用者指定契約來源」（研究卡已否決該方向）：路徑不可由環境變數
# 或設定檔指定，只有「artifact 內」與「repo 內」兩個固定位置。

require "yaml"
require "json"
require "set"

module OMOS
  module Contract
    class GovernanceSourceError < StandardError; end

    # artifact 根目錄：安裝後是 versions/<artifact-id>，開發時是
    # product/personal-memory。
    ARTIFACT_ROOT = File.expand_path("../..", __dir__)
    GOVERNANCE_DIR = File.join(ARTIFACT_ROOT, "governance")
    REPO_ROOT = File.expand_path("../../../..", __dir__)

    # artifact 內與 repo 內採**相同的相對結構**，materialize 是直接複製，
    # Slice C 的 drift gate 也因此只需逐路徑比對。
    GOVERNANCE_ROOT = Dir.exist?(GOVERNANCE_DIR) ? GOVERNANCE_DIR : REPO_ROOT
    ARTIFACT_LOCAL_GOVERNANCE = (GOVERNANCE_ROOT == GOVERNANCE_DIR)

    SHARED_LIB = File.join(GOVERNANCE_ROOT, "scripts/lib")
    SPEC_PATH = File.join(GOVERNANCE_ROOT, "規格/v0.1/personal-harness-integration.yaml")
    VOCAB_PATH = File.join(GOVERNANCE_ROOT, "規格/v0.1/common-vocabulary.yaml")

    # artifact 自帶治理檔時，缺任何一個都必須當場失敗——不回退、不猜。
    if ARTIFACT_LOCAL_GOVERNANCE
      %w[omos_contract_helpers host_session_binding_shape personal_memory_resource_evaluator
         weekly_closeout_history minimal_evidence_package_shape runtime_log_oracle
         personal_memory_host_binding].each do |lib|
        path = File.join(SHARED_LIB, "#{lib}.rb")
        raise GovernanceSourceError, "PACKAGED_GOVERNANCE_MISSING: #{path}" unless File.file?(path)
      end
      [SPEC_PATH, VOCAB_PATH].each do |path|
        raise GovernanceSourceError, "PACKAGED_GOVERNANCE_MISSING: #{path}" unless File.file?(path)
      end
    end

    # 共用 evaluator：從上面解析出的單一來源載入，產品端不新寫第二套。
    require File.join(SHARED_LIB, "omos_contract_helpers")
    require File.join(SHARED_LIB, "host_session_binding_shape")
    require File.join(SHARED_LIB, "personal_memory_resource_evaluator")
    require File.join(SHARED_LIB, "weekly_closeout_history")
    require File.join(SHARED_LIB, "minimal_evidence_package_shape")
    require File.join(SHARED_LIB, "runtime_log_oracle")
    require File.join(SHARED_LIB, "personal_memory_host_binding")

    ResourceEvaluator = PersonalMemoryResourceEvaluator
    BindingShape = HostSessionBindingShape
    CloseoutHistory = WeeklyCloseoutHistory
    Shape = MinimalEvidencePackageShape
    # 事後 conformance oracle。**不得用於寫入治理路徑**——寫入保護是
    # OMOS::Runtime 的 pre-write 判定加上 SQLite constraint/trigger。
    LogOracle = RuntimeLogOracle
    # 切片 2 的 Host 適配 evaluator：安裝 safe-merge、shadow、health、
    # bootstrap 與 effective_scope 推導全部委派它。
    HostBinding = PersonalMemoryHostBinding

    module_function

    def spec
      @spec ||= YAML.safe_load(File.read(SPEC_PATH), permitted_classes: [], aliases: false)
    end

    def vocab
      @vocab ||= YAML.safe_load(File.read(VOCAB_PATH), permitted_classes: [], aliases: false)
    end

    def runtime
      spec.fetch("personal_memory_runtime")
    end

    # 契約裡宣告的執行參數，全部在評估當下讀上游，產品端不留副本。
    def store_engine = runtime.dig("store", "engine")
    def journal_mode = runtime.dig("store", "journal_mode")
    def genesis_version = runtime.dig("store", "genesis_version")
    def access_surfaces = runtime.fetch("access_surfaces")
    def forbidden_surfaces = runtime.fetch("forbidden_access_surfaces")
    def write_path = runtime.fetch("write_path")
    def read_path = runtime.fetch("read_path")
    # 被拒的操作走到 policy check 就停了——沒有 transaction、沒有 store write。
    # 讓它沿用 write_path 會變成「宣稱走過 RUNTIME_TRANSACTION／STORE_WRITE
    # 卻說沒有 transaction」，語意自相矛盾（2026-10-02 review P1）。
    def rejected_path = runtime.fetch("rejected_path")
    def requested_path = runtime.fetch("requested_path")

    # 一個 scope mode 對應的 governance 配對。
    #
    # 列上的 `governance.ownership_mode` 與 `visibility_scope` **不得各自選**，
    # 必須由 `applicability.scope_mode` 經 `mode_definitions` 推導——那是契約
    # 裡唯一宣告配對的地方（`row_governance_derivation`）。
    #
    # 修前產品寫死 `EMPLOYEE_OWNED`／`EMPLOYEE_PRIVATE`：前者不在任何宣告的
    # 詞彙裡，後者是 mode 的名字而不是 visibility scope，於是「以配對其中
    # 一半命名的欄位」裝的是配對本身的名字。而 `minimal_evidence_package_shape`
    # 早就在比對這個映射——**一個 validator 假設了推導，寫入端卻沒做。**
    def governance_pair_for(scope_mode)
      mode = spec.fetch("ownership_visibility_contract")
                 .fetch("mode_definitions")[scope_mode]
      return nil if mode.nil?

      { "ownership_mode" => mode.fetch("ownership_mode"),
        "visibility_scope" => mode.fetch("visibility_scope") }
    end

    # 召回 pack 的必填欄位——從契約讀，產品端不重列。
    def recall_pack_required_fields
      spec.fetch("recall_context_pack").fetch("contract").fetch("pack_required_fields")
    end
    # delivered = 這一版真的能產出可信 HostSessionBinding 的 Host。
    # known = 契約認識、能評估設定面的 Host（含 blocked）。兩者分開是 Owner
    # 2026-09-20 的裁決：blocked 不等於不認識，設定面評估必須維持。
    def supported_hosts = runtime.fetch("supported_hosts_v1")
    def blocked_hosts = runtime.fetch("blocked_hosts_v1", {}).keys
    def known_hosts = supported_hosts + blocked_hosts

    def id_templates
      spec.dig("personal_memory_resource_contracts", "shared_constraints", "id_templates")
    end

    def row_identity_field(kind)
      runtime.dig("row_contract", "identity_fields", kind)
    end

    # row id 形狀：沿用切片 A 既有的 template 展開（含 UUIDv7 version／variant
    # nibble），UUID 版本由上游 identifiers.omos_generated.algorithm 推導，
    # 產品端不寫死。
    def id_pattern(kind)
      @id_patterns ||= {}
      @id_patterns[kind] ||= begin
        digit = Shape.build_bindings(spec, vocab, {})[0][:uuid_version_digit]
        Regexp.new("\\A#{Shape.build_id_template_pattern(id_templates.fetch(kind), digit)}\\z")
      end
    end

    # HostSessionBinding 的形狀參數——與切片 1／2 的 validator 用同一組來源。
    #
    # 這裡有兩個**不能共用**的 seam（repair-03 P1-1：共用會讓 blocked host
    # 繞過 bootstrap 直接被 Runtime 授權）：
    #
    #   binding_shape_bindings        純形狀／composition 判定。問的是
    #                                 「executor_ref 是不是契約認識的 Host」，
    #                                 因此認 known_hosts（含 blocked）。
    #   runtime_authorization_bindings Runtime 真正的授權閘。問的是
    #                                 「這一版准不准這個 Host 動 store」，
    #                                 只認 delivered（supported_hosts_v1）。
    def binding_shape_bindings = binding_bindings_for(known_hosts)

    # Runtime 授權用：blocked host 的 binding 到這裡一律擋下，不論它形狀多合法。
    def runtime_authorization_bindings = binding_bindings_for(supported_hosts)

    def binding_bindings_for(hosts)
      identity = spec.dig("runtime_policy", "portable_record_contract", "executor_provenance_fields")
      additional = runtime.dig("host_session_binding", "additional_fields")
      {
        identity_fields: identity,
        additional_fields: additional,
        allowed_fields: identity + additional,
        forbidden_fields: runtime.dig("host_session_binding", "forbidden_fields"),
        supported_hosts: hosts,
        visibility_scopes: (spec.dig("ownership_visibility_contract", "visibility_scopes") || {}).keys
      }
    end

    def disposition_categories
      ((spec.dig("historical_comparison", "categories") || []) + ["NEEDS_ORG_FOLLOWUP"]).to_set
    end

    def candidate_ref_prefix = id_templates["PersonalMemoryCandidate"].to_s.split("{").first
    def record_ref_prefix = id_templates["PersonalMemoryRecord"].to_s.split("{").first

    # --- 治理判定：一律委派共用 evaluator，產品端不自己判 ---------------

    # 落地前的本體判定。indexes 由呼叫端用**store 目前已寫入的列**建出來，
    # 與切片 1 runtime validator 的做法相同。
    def resource_problem(kind, resource, store_rows)
      cases = store_rows.map do |row|
        { "resource_type" => row[:kind], "resource" => row[:resource], "case_id" => row[:row_id] }
      end
      cases << { "resource_type" => kind, "resource" => resource, "case_id" => resource[row_identity_field(kind)] }
      problems = ResourceEvaluator.resource_failures(
        spec, vocab, ResourceEvaluator.build_indexes(cases),
        { "resource_type" => kind, "resource" => resource }
      )
      problems.empty? ? nil : problems
    end

    # Runtime 的授權閘走這支——只認已交付的 Host。純形狀比對要用
    # binding_shape_bindings，不要圖方便共用這一支。
    # **`visibility_scope_of` 已移除（2026-10-05）。**
    #
    # 它是 A-seam 第一版加的 mode→scope 映射 helper，唯一的呼叫者是
    # `Runtime#row_readable?`；那條路徑依 K1 裁決撤除之後，它變成
    # **零呼叫者的 dormant seam** ——正是 Owner 在 B4 §2 否決的那種東西。
    #
    # 映射本身在契約裡（`ownership_visibility_contract.mode_definitions.<mode>
    # .visibility_scope`），D1～D3 重啟時直接讀契約即可，不需要先留一支沒人用
    # 的 helper。
    #
    # 另見 CARD-VISIBILITY-FIELD-SEMANTICS-CLEANUP：那兩個欄位在契約裡有
    # **兩套沒對齊的詞彙**，不是單純命名誤導。

    def binding_problem(binding)
      BindingShape.binding_problem(binding, runtime_authorization_bindings)
    end

    # 事後 conformance 用：把 operation journal 交給切片 1 的 oracle 判定。
    # 這是證據，不是保護——呼叫點只會出現在 test/，不會出現在 runtime.rb。
    def runtime_log_bindings
      tmpl = id_templates
      {
        engine: store_engine, journal_mode: journal_mode,
        surfaces: access_surfaces, forbidden_surfaces: forbidden_surfaces,
        supported_hosts: supported_hosts,
        identity_fields: spec.dig("runtime_policy", "portable_record_contract", "executor_provenance_fields"),
        # repair-04 P2：事後 oracle 判的是「這份 journal 記下來的操作當初該不該
        # 被允許」，因此必須拿**與 Runtime 授權閘同一組** host set。用
        # binding_shape_bindings（known_hosts）會讓一份 Codex 的 journal 被判
        # 合法——真正的 Runtime 已經擋住了，但證據與授權會對不起來。
        binding_shape: runtime_authorization_bindings,
        write_path: write_path, read_path: read_path,
        rejected_path: rejected_path,
        requested_path: requested_path,
        id_patterns: tmpl.keys.each_with_object({}) { |k, h| h[k] = id_pattern(k) },
        spec: spec, common_vocab: vocab,
        row_identity_fields: runtime.dig("row_contract", "identity_fields"),
        disposition_categories: disposition_categories,
        candidate_ref_prefix: candidate_ref_prefix, record_ref_prefix: record_ref_prefix,
        genesis_version: genesis_version
      }
    end

    def runtime_log_problem(log)
      b = runtime_log_bindings
      missing = LogOracle.missing_binding_keys(b)
      raise "oracle bindings 缺少 #{missing.inspect}" unless missing.empty?

      LogOracle.runtime_log_failure(log, b)
    end

    # closeout 歷程判定：entries 是同一個 review_period_id 依序的 closeout。
    def closeout_history_problem(review_period_id, entries)
      CloseoutHistory.weekly_review_cycle_failure(
        { "review_period_id" => review_period_id, "closeouts" => entries },
        disposition_categories, candidate_ref_prefix, record_ref_prefix
      )
    end
  end
end
