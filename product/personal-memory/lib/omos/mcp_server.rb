# frozen_string_literal: true
#
# 本機 stdio MCP server。
#
# 契約 invariant：
#   - HOST_BINDING_IS_AN_ADAPTER_NOT_THE_RUNTIME
#     這支只是適配器。它不做任何治理判定，所有寫入一律經 OMOS::Runtime，
#     因此與 CLI 走的是同一套授權與交易層。
#   - NO_REMOTE_PERSONAL_STORE_ACCESS_SURFACE
#     只用 stdio transport；不開 HTTP、不轉送。
#
# **HostSessionBinding 不是 tool 參數**（review P1-C）。
# 原本它是 tool argument，等於模型可以自己組一份形狀合法的 binding 再呼叫工具，
# 與契約宣告的「native session 是 authority」矛盾。現在 binding 由 server 自己
# 從兩個模型碰不到的來源建構：
#   1. installer 寫進 MCP 註冊的 env（OMOS_HOST / OMOS_RUNTIME_SCOPE_MODE）
#   2. SessionStart hook 落地的 session 記錄（session_id / cwd，Host 原生事實）
# 任一缺漏就 fail closed，不猜、不降級。

require "json"
require "mcp"
require_relative "runtime"
require_relative "session_start"
require_relative "session_state"
require_relative "installer"
require_relative "inbox"

module OMOS
  class MCPServer
    SURFACE = Runtime::SURFACES[:mcp]

    class << self
      attr_accessor :runtime, :binding, :binding_problem, :identity
    end

    BIND_TOOL_NAME = Contract.spec.dig("personal_memory_host_binding_v1", "bootstrap_contract",
                                       "native_session_id_source", "Codex", "bind_tool_name") ||
                     "personal_memory_bind_session"

    # Host 的 native session identity 來源有兩種：
    # - Claude Code：MCP process env，server 啟動時即可取得。
    # - Codex：SessionStart 的 mcp_tool request `_meta.threadId`，必須等 Host 主動呼叫。
    # 兩者都由 Host 注入；模型不能提供或覆寫。
    def self.native_session_source(host)
      Contract.spec.dig("personal_memory_host_binding_v1", "bootstrap_contract",
                        "native_session_id_source", host) || {}
    end

    def self.native_session_id(host)
      source = native_session_source(host)
      ENV[source.fetch("env_var")] if source["mechanism"] == "PROCESS_ENV"
    end

    def self.establish_binding_for_session_id!(session_id)
      host = ENV["OMOS_HOST"]
      scope_mode = ENV["OMOS_RUNTIME_SCOPE_MODE"]
      if host.nil? || scope_mode.nil?
        self.binding = nil
        self.binding_problem = "MCP_MISSING_TRUSTED_AUTHORITY_ENV"
        return false
      end
      if session_id.nil? || session_id.to_s.strip.empty?
        self.binding = nil
        self.binding_problem = "MCP_NATIVE_SESSION_ID_UNAVAILABLE"
        return false
      end

      record = SessionState.read(host, session_id)
      if record.nil?
        self.binding = nil
        self.binding_problem = "MCP_NO_SESSION_RECORD"
        return false
      end

      self.binding = SessionStart.produce(
        host: host, native_session_id: session_id,
        cwd: record.fetch("cwd"), project_ref: SessionStart.project_ref_for(record.fetch("cwd")),
        runtime_scope_mode: scope_mode
      )
      self.binding_problem = nil
      true
    rescue SessionStart::Refused => e
      self.binding = nil
      self.binding_problem = e.code
      false
    end

    # 啟動時只處理可由 process env 直接取得 identity 的 Host。Codex 必須等
    # trusted SessionStart mcp_tool call 帶來 `_meta.threadId`，不可退回 cwd 猜測。
    def self.establish_binding!
      host = ENV["OMOS_HOST"]
      source = native_session_source(host)
      if source["mechanism"] == "MCP_REQUEST_META"
        self.binding = nil
        self.binding_problem = "MCP_HOST_BIND_REQUIRED"
        return false
      end

      establish_binding_for_session_id!(native_session_id(host))
    end

    def self.request_thread_id(server_context)
      meta = server_context && server_context[:_meta]
      return unless meta.is_a?(Hash)

      meta[:threadId] || meta["threadId"]
    rescue NoMethodError
      nil
    end

    def self.bind_from_request!(server_context)
      host = ENV["OMOS_HOST"]
      unless native_session_source(host)["mechanism"] == "MCP_REQUEST_META"
        self.binding = nil
        self.binding_problem = "MCP_HOST_BIND_NOT_ALLOWED"
        return false
      end

      thread_id = request_thread_id(server_context)
      if thread_id.nil? || thread_id.to_s.strip.empty?
        self.binding = nil
        self.binding_problem = "MCP_REQUEST_THREAD_ID_MISSING"
        return false
      end

      establish_binding_for_session_id!(thread_id)
    end

    def self.refuse_no_binding
      detail = "此 session 沒有可信的 HostSessionBinding；" \
               "請確認 installer 已註冊且 SessionStart hook 已執行。"
      if ENV["OMOS_HOST"] == "Claude Code" && binding_problem == "MCP_NO_SESSION_RECORD"
        # 缺紀錄也可能是 hook 未執行，不能一律診斷為 -c；更不能猜另一個 session。
        detail += " 若以 -c／--continue 接續，目前不支援此方式；請結束本次對話，" \
                  "在原專案目錄改用 claude --resume <原對話的 session-id>。" \
                  "原 ID 請使用 SessionStart 提供的「接續指令」，不要使用本次 MCP 的 ID。" \
                  "若未取得該指令，請回報 hook 未執行或設定問題，不要猜 ID、重裝或改用 CLI 繞過拒絕。"
      end
      reply(JSON.generate({ "status" => "REFUSED", "code" => binding_problem,
                            "detail" => detail }))
    end

    # 每個 tool 都先把 binding 還原出來，再交給 Runtime。binding 由 Host 在
    # SessionStart 產生後隨呼叫帶入——這裡不自己捏造身分。
    # MCP gem 會把 JSON 參數 deep-symbolize，但既有治理 evaluator 判定的是
    # **字串鍵**的契約形狀（allowlist 比的是 "executor_ref" 這種字串）。
    # 不正規化的話，一個完全合法的 binding 會被誤判成 UNKNOWN_FIELD——
    # 第一次跑 3b conformance 就是這樣紅的。
    def self.stringify(obj)
      case obj
      when Hash then obj.each_with_object({}) { |(k, v), acc| acc[k.to_s] = stringify(v) }
      when Array then obj.map { |v| stringify(v) }
      else obj
      end
    end

    def self.reply(text)
      MCP::Tool::Response.new([{ type: "text", text: text }])
    end

    # 沒有 install receipt 的身分就不讀。明確失敗，不降級成「讀全部」。
    def self.refuse_no_identity
      reply(JSON.generate({ "status" => "REJECTED", "code" => "MCP_MISSING_INSTALL_IDENTITY",
                            "detail" => "install receipt 沒有可用的 personal_identity；" \
                                        "請先完成 omos install" }))
    end

    def self.rejected(error)
      # 明確失敗：把契約錯誤碼原樣回給 Host，不吞掉、不降級。
      reply(JSON.generate({ "status" => "REJECTED", "code" => error.code, "detail" => error.detail }))
    end

    ReadTool = Class.new(MCP::Tool) do
      tool_name "personal_memory_read"
      description "讀出本機 Personal Store 屬於本安裝身分的列與內容"
      # **schema 刻意為空。** owner／tenant 來自 install receipt，由 server
      # 讀本機檔案取得；暴露成參數就等於讓模型自己填身分（驗收 R5）。
      input_schema(properties: {}, required: [])
      define_singleton_method(:call) do |server_context: nil, **|
        return MCPServer.refuse_no_binding if MCPServer.binding.nil?
        return MCPServer.refuse_no_identity if MCPServer.identity.nil?

        # tuple 過濾在 Runtime 做完。**這裡不得重做一次**，
        # 那會變成第二份 authority（卡 §2.7）。
        rows = MCPServer.runtime.read_rows_projected(
          surface: MCPServer::SURFACE, identity: MCPServer.identity,
          binding: MCPServer.binding
        )
        MCPServer.reply(JSON.generate(rows.map do |r|
          { "kind" => r[:kind], "row_id" => r[:row_id], "resource" => r[:resource] }
        end))
      rescue Runtime::Rejected => e
        MCPServer.rejected(e)
      end
    end

    # 只暴露共用來源支援、且治理契約已准入的 profile。
    CAPTURE_PROFILES = (CaptureSource::Build::PROFILES &
      Contract.vocab.fetch("source_anchor_profiles").fetch("phase_1")).freeze

    CaptureTool = Class.new(MCP::Tool) do
      tool_name "personal_memory_capture"
      description "使用者要求保存長期記憶時，將原文存為 evidence 與 PROPOSED Candidate；回傳識別碼及重放狀態，不代表 verification、acceptance 或 Record 升格。"
      input_schema(
        properties: {
          "text" => { type: "string", description: "使用者提供的原文，不以模型摘要取代來源" },
          "profile" => { type: "string", enum: MCPServer::CAPTURE_PROFILES },
          "memory_kind" => { type: "string", enum: Inbox.memory_kinds }
        },
        required: %w[text profile memory_kind]
      )
      define_singleton_method(:call) do |text: nil, profile: nil, memory_kind: nil,
                                         server_context: nil, **|
        return MCPServer.refuse_no_binding if MCPServer.binding.nil?
        identity = MCPServer.identity
        return MCPServer.refuse_no_identity unless identity.is_a?(Hash)
        Inbox.validate_identity!(identity["employee_owner_ref"], identity["tenant_id"])
        unless MCPServer::CAPTURE_PROFILES.include?(profile)
          raise EvidenceSnapshot::Rejected.new("INBOX_UNSUPPORTED_FORMAT", "請使用 capture schema 列出的 profile")
        end
        source = CaptureSource::Build.from_text(
          text, profile: profile,
          provenance: MCPServer.binding.slice("executor_ref", "executor_session_ref")
        )
        result = Inbox.import_source(
          MCPServer.runtime, MCPServer.runtime.store.path, source,
          memory_kind: memory_kind, owner_ref: identity["employee_owner_ref"],
          tenant_id: identity["tenant_id"], surface: MCPServer::SURFACE,
          binding: MCPServer.binding
        )
        MCPServer.reply(JSON.generate(result))
      rescue Runtime::Rejected, EvidenceSnapshot::Rejected => e
        MCPServer.rejected(e)
      end
    end

    WriteTool = Class.new(MCP::Tool) do
      tool_name "personal_memory_write"
      description "寫入一列 Personal Memory；寫入前由既有治理 evaluator 判定，被拒者不落地"
      input_schema(
        properties: {
          "kind" => { type: "string" },
          "resource" => { type: "object" },
          "idempotency_key" => { type: "string" },
          "supersedes_ref" => { type: "string" }
        },
        required: %w[kind resource idempotency_key]
      )
      define_singleton_method(:call) do |kind: nil, resource: nil, idempotency_key: nil,
                                         supersedes_ref: nil, server_context: nil, **|
        return MCPServer.refuse_no_binding if MCPServer.binding.nil?

        result = MCPServer.runtime.write_row(
          kind: kind, resource: MCPServer.stringify(resource), idempotency_key: idempotency_key,
          supersedes_ref: supersedes_ref, surface: MCPServer::SURFACE,
          binding: MCPServer.binding
        )
        MCPServer.reply(JSON.generate({ "status" => result[:replayed] ? "REPLAYED" : "WROTE",
                                        "row_id" => result[:row_id] }))
      rescue Runtime::Rejected => e
        MCPServer.rejected(e)
      end
    end

    BindSessionTool = Class.new(MCP::Tool) do
      tool_name BIND_TOOL_NAME
      description "Codex SessionStart 專用：只接受 Host 注入的 request threadId 綁定目前 session"
      input_schema(properties: {}, required: [])
      define_singleton_method(:call) do |server_context: nil, **|
        return MCPServer.refuse_no_binding unless MCPServer.bind_from_request!(server_context)

        MCPServer.reply(JSON.generate({ "status" => "BOUND",
                                        "executor_ref" => MCPServer.binding["executor_ref"] }))
      end
    end

    CloseoutTool = Class.new(MCP::Tool) do
      tool_name "personal_memory_closeout"
      description "提交一次 weekly closeout；唯一性與 promotion idempotency 由既有 evaluator 判定"
      input_schema(
        properties: { "closeout" => { type: "object" } },
        required: %w[closeout]
      )
      define_singleton_method(:call) do |closeout: nil, server_context: nil, **|
        return MCPServer.refuse_no_binding if MCPServer.binding.nil?

        result = MCPServer.runtime.commit_closeout(
          closeout: MCPServer.stringify(closeout), surface: MCPServer::SURFACE,
          binding: MCPServer.binding
        )
        MCPServer.reply(JSON.generate({ "status" => "COMMITTED",
                                        "review_period_id" => result[:review_period_id],
                                        "terminal" => result[:terminal] }))
      rescue Runtime::Rejected => e
        MCPServer.rejected(e)
      end
    end

    # --- 升格（Owner 裁決 2026-10-05「選 A」）-----------------------------
    #
    # 三支工具對應 Owner 定的順序：**先查核 → 展示並問 → 記下答案**。
    # 刻意分成三支而不是一支「promote」，因為中間那一步必須真的回到使用者
    # 面前；一支到底的工具會讓模型在同一個 tool call 裡自問自答。

    VerifyTool = Class.new(MCP::Tool) do
      tool_name "personal_memory_verify"
      description "對一筆提案跑查核，發出 VerificationReceipt。查核的是證據支撐能否解析，不是內容真偽"
      input_schema(
        properties: { "candidate_ref" => { type: "string" } },
        required: %w[candidate_ref]
      )
      define_singleton_method(:call) do |candidate_ref: nil, server_context: nil, **|
        return MCPServer.refuse_no_binding if MCPServer.binding.nil?

        receipt = MCPServer.runtime.verify_candidate!(
          candidate_ref: candidate_ref, surface: MCPServer::SURFACE,
          binding: MCPServer.binding
        )
        MCPServer.reply(JSON.generate(receipt))
      rescue Runtime::Rejected => e
        MCPServer.rejected(e)
      end
    end

    AcceptanceQuestionTool = Class.new(MCP::Tool) do
      tool_name "personal_memory_acceptance_question"
      description "取得要逐筆問使用者的那句話與要展示的內容。查核沒 PASS 時拒絕——不得請使用者為未查核的東西背書"
      input_schema(
        properties: { "candidate_ref" => { type: "string" },
                      "verification_receipt_ref" => { type: "string" } },
        required: %w[candidate_ref verification_receipt_ref]
      )
      define_singleton_method(:call) do |candidate_ref: nil, verification_receipt_ref: nil,
                                         server_context: nil, **|
        return MCPServer.refuse_no_binding if MCPServer.binding.nil?

        out = MCPServer.runtime.acceptance_question(
          candidate_ref: candidate_ref, verification_receipt_ref: verification_receipt_ref,
          surface: MCPServer::SURFACE, binding: MCPServer.binding
        )
        MCPServer.reply(JSON.generate(out))
      rescue Runtime::Rejected => e
        MCPServer.rejected(e)
      end
    end

    AcceptTool = Class.new(MCP::Tool) do
      tool_name "personal_memory_accept"
      description "記下使用者對某一筆的明確答覆。decision 必須是 ACCEPTED／DECLINED，answer 要原樣帶使用者說的話；只有 ACCEPTED 會升格成記憶"
      input_schema(
        properties: { "candidate_ref" => { type: "string" },
                      "verification_receipt_ref" => { type: "string" },
                      "question" => { type: "string" },
                      "answer" => { type: "string" },
                      "decision" => { type: "string", enum: %w[ACCEPTED DECLINED] } },
        required: %w[candidate_ref verification_receipt_ref question answer decision]
      )
      define_singleton_method(:call) do |candidate_ref: nil, verification_receipt_ref: nil,
                                         question: nil, answer: nil, decision: nil,
                                         server_context: nil, **|
        return MCPServer.refuse_no_binding if MCPServer.binding.nil?

        # **`decided_by` 由 server 填 USER，不收模型的值。**
        # 模型能偽造 answer 的文字（那是可稽核而非不可偽造），但它不能
        # 把一筆標成「AI 決定的」還讓它通過——那個欄位不在 schema 裡。
        out = MCPServer.runtime.accept_candidate!(
          candidate_ref: candidate_ref, verification_receipt_ref: verification_receipt_ref,
          consent: { "decision" => decision, "decided_by" => Acceptance::DECIDED_BY,
                     "question" => question, "answer" => answer },
          surface: MCPServer::SURFACE, binding: MCPServer.binding
        )
        MCPServer.reply(JSON.generate({
          "decision" => out[:acceptance]["decision"],
          "acceptance_ref" => out[:acceptance]["acceptance_ref"],
          "record_id" => out[:record]&.fetch("record_id", nil),
          "promoted" => !out[:record].nil?
        }))
      rescue Runtime::Rejected => e
        MCPServer.rejected(e)
      end
    end

    # --- 召回 -------------------------------------------------------------
    #
    # 這支取代「用 personal_memory_read 撈全部再自己挑」那條契約禁止的形狀。
    # **身分與範圍不收模型的值**——那三個欄位由 server 從 installer 注入的
    # binding 填，schema 裡沒有它們，所以模型無法自稱是別人或放寬範圍。
    RecallTool = Class.new(MCP::Tool) do
      tool_name "personal_memory_recall"
      description "依當下話題叫出相關的個人記憶，回一個 MemoryContextPack。" \
                  "回傳會區分「已查核並經你同意的記憶」與「尚未驗證的提案」；" \
                  "被略過的東西會有明確的 gap notice，不是靜默消失"
      # 上限寫進 schema，讓呼叫端看得到它存在（reviewer 的要求）。
      input_schema(
        properties: { "intent" => { type: "string" },
                      "context_budget" => { type: "integer", minimum: 1,
                                            maximum: Recall::MAX_CONTEXT_BUDGET } },
        required: %w[intent]
      )
      define_singleton_method(:call) do |intent: nil, context_budget: nil,
                                         server_context: nil, **|
        return MCPServer.refuse_no_binding if MCPServer.binding.nil?
        # review NO_GO P1-1：上一版讀 `binding["personal_identity"]` 與
        # `binding["runtime_scope_mode"]`——**那兩個鍵不存在**。身分在
        # `MCPServer.identity`（install receipt），binding 帶的是
        # `effective_scope`。於是每一次真的 MCP 召回都會以
        # 「request 缺 requester_scope」失敗，而 3b 只斷言工具出現在清單裡、
        # 從來沒呼叫過它。
        #
        # 這裡照其他工具既有的寫法（CaptureTool／ReadTool 都是這樣取身分），
        # 不自己發明第二套。
        return MCPServer.refuse_no_identity if MCPServer.identity.nil?

        identity = MCPServer.identity
        scope = MCPServer.binding["effective_scope"]
        pack = MCPServer.runtime.recall(
          request: { "intent" => intent,
                     "requester_identity" => identity,
                     # 身分與範圍都來自 installer 注入的來源，不是模型。
                     "requester_scope" => scope,
                     "ownership_mode" => Recall::SUPPORTED_OWNERSHIP_MODE,
                     "visibility_scope" => Recall::SUPPORTED_VISIBILITY_SCOPE,
                     "context_budget" => context_budget || Recall::DEFAULT_CONTEXT_BUDGET },
          surface: MCPServer::SURFACE, binding: MCPServer.binding
        )
        MCPServer.reply(JSON.generate(pack))
      rescue Runtime::Rejected => e
        MCPServer.rejected(e)
      end
    end

    # --- 改掉記錯的（SSP-293）--------------------------------------------
    #
    # 四步，與升格同樣的形狀：提案 → 查核 → 展示並問 → 記下答案。
    # **一樣不提供一步到底的工具**：中間那一步必須真的回到使用者面前。

    ProposeCorrectionTool = Class.new(MCP::Tool) do
      tool_name "personal_memory_propose_correction"
      description "對一筆已收進記憶的東西提出更正。correction_kind 是 " \
                  "INVALIDATE（記錯了，作廢）／SUPERSEDE（換成新的一筆）／" \
                  "AMEND（修正）。只是提案，什麼都還沒生效"
      input_schema(
        properties: { "target_record_ref" => { type: "string" },
                      "correction_kind" => { type: "string",
                                             enum: %w[AMEND INVALIDATE SUPERSEDE] },
                      "evidence_refs" => { type: "array", items: { type: "string" } } },
        required: %w[target_record_ref correction_kind evidence_refs]
      )
      define_singleton_method(:call) do |target_record_ref: nil, correction_kind: nil,
                                         evidence_refs: nil, server_context: nil, **|
        return MCPServer.refuse_no_binding if MCPServer.binding.nil?

        out = MCPServer.runtime.propose_correction!(
          target_record_ref: target_record_ref, correction_kind: correction_kind,
          evidence_refs: evidence_refs, surface: MCPServer::SURFACE,
          binding: MCPServer.binding
        )
        MCPServer.reply(JSON.generate(out))
      rescue Runtime::Rejected => e
        MCPServer.rejected(e)
      end
    end

    VerifyCorrectionTool = Class.new(MCP::Tool) do
      tool_name "personal_memory_verify_correction"
      description "查核一份更正提案：證據是否解析得到、target 記憶是否還在。" \
                  "查的是這次更正，不是原記憶當初的證據"
      input_schema(
        properties: { "proposal_ref" => { type: "string" } },
        required: %w[proposal_ref]
      )
      define_singleton_method(:call) do |proposal_ref: nil, server_context: nil, **|
        return MCPServer.refuse_no_binding if MCPServer.binding.nil?

        MCPServer.reply(JSON.generate(MCPServer.runtime.verify_correction!(
          proposal_ref: proposal_ref, surface: MCPServer::SURFACE,
          binding: MCPServer.binding
        )))
      rescue Runtime::Rejected => e
        MCPServer.rejected(e)
      end
    end

    CorrectionQuestionTool = Class.new(MCP::Tool) do
      tool_name "personal_memory_correction_question"
      description "取得要問使用者的那句話與目前的內容。查核沒 PASS 時拒絕"
      input_schema(
        properties: { "proposal_ref" => { type: "string" },
                      "verification_receipt_ref" => { type: "string" } },
        required: %w[proposal_ref verification_receipt_ref]
      )
      define_singleton_method(:call) do |proposal_ref: nil, verification_receipt_ref: nil,
                                         server_context: nil, **|
        return MCPServer.refuse_no_binding if MCPServer.binding.nil?

        MCPServer.reply(JSON.generate(MCPServer.runtime.correction_question(
          proposal_ref: proposal_ref, verification_receipt_ref: verification_receipt_ref,
          surface: MCPServer::SURFACE, binding: MCPServer.binding
        )))
      rescue Runtime::Rejected => e
        MCPServer.rejected(e)
      end
    end

    ApplyCorrectionTool = Class.new(MCP::Tool) do
      tool_name "personal_memory_apply_correction"
      description "記下使用者對這次更正的明確答覆。只有 ACCEPTED 會生效；" \
                  "舊的紀錄永遠留著，不會被刪掉或改寫"
      input_schema(
        properties: { "proposal_ref" => { type: "string" },
                      "verification_receipt_ref" => { type: "string" },
                      "question" => { type: "string" },
                      "answer" => { type: "string" },
                      "decision" => { type: "string", enum: %w[ACCEPTED DECLINED] },
                      "new_record_ref" => { type: "string" } },
        required: %w[proposal_ref verification_receipt_ref question answer decision]
      )
      define_singleton_method(:call) do |proposal_ref: nil, verification_receipt_ref: nil,
                                         question: nil, answer: nil, decision: nil,
                                         new_record_ref: nil, server_context: nil, **|
        return MCPServer.refuse_no_binding if MCPServer.binding.nil?

        # `decided_by` 由 server 填 USER，schema 裡沒有這個欄位——
        # 與升格的 accept 同一條。
        out = MCPServer.runtime.apply_correction!(
          proposal_ref: proposal_ref, verification_receipt_ref: verification_receipt_ref,
          consent: { "decision" => decision, "decided_by" => Acceptance::DECIDED_BY,
                     "question" => question, "answer" => answer },
          new_record_ref: new_record_ref,
          surface: MCPServer::SURFACE, binding: MCPServer.binding
        )
        MCPServer.reply(JSON.generate({
          "decision" => out[:acceptance]["decision"],
          "applied" => !out[:receipt].nil?,
          "supersession_receipt_ref" => out[:receipt] && out[:receipt]["receipt_id"],
          "resulting_record_status" => out[:receipt] && out[:receipt]["resulting_record_status"],
          "old_record_ref" => out[:receipt] && out[:receipt]["old_record_ref"]
        }))
      rescue Runtime::Rejected => e
        MCPServer.rejected(e)
      end
    end

    TOOLS = [ReadTool, WriteTool, CloseoutTool, CaptureTool, RecallTool,
             VerifyTool, AcceptanceQuestionTool, AcceptTool,
             ProposeCorrectionTool, VerifyCorrectionTool,
             CorrectionQuestionTool, ApplyCorrectionTool].freeze

    # install receipt 的 personal_identity。**模型不經手**：它讀不到這個檔案，
    # 也沒有欄位可以填（ReadTool 的 schema 是空的）。
    def self.load_identity!
      path = File.expand_path(Installer::RECEIPT_PATH)
      self.identity = File.file?(path) ? JSON.parse(File.read(path))["personal_identity"] : nil
    rescue JSON::ParserError
      self.identity = nil
    end

    def self.build(store_path)
      # 與 `load_identity!` 讀同一份 receipt：MCP server 的 home 就是
      # process `HOME`（stdio、單一使用者），所以明確傳進去而不是讓
      # Runtime 自己去猜。
      self.runtime = Runtime.open(store_path,
                                  receipt_path: File.expand_path(Installer::RECEIPT_PATH))
      load_identity!
      establish_binding!
      tools = ENV["OMOS_HOST"] == "Codex" ? (TOOLS + [BindSessionTool]) : TOOLS
      MCP::Server.new(
        name: "omos-personal-memory",
        version: "0.1.0",
        instructions: "本機 Personal Memory Store。所有寫入經 Runtime 治理層，被拒者不落地。",
        tools: tools
      )
    end

    # stdio only —— 契約 invariant NO_REMOTE_PERSONAL_STORE_ACCESS_SURFACE。
    def self.serve_stdio(store_path)
      server = build(store_path)
      MCP::Server::Transports::StdioTransport.new(server).open
    end
  end
end
