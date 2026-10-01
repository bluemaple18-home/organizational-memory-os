# frozen_string_literal: true
#
# Runtime 治理層。CLI 與（3b 的）MCP server 都只能經由這裡碰 store。
#
# **Owner 裁決的核心約束：該拒絕的寫入，要在落地前就被同一套治理邏輯拒絕。**
# 因此所有判定都發生在 `store.transaction` 之外、之前；被拒絕的寫入完全不進
# 交易，資料庫裡不會出現該筆。operation journal 仍然寫，但它的角色是
# **可重播的證據**，供事後審計與 conformance 比對，不是保護機制本身。
#
# 判定一律委派 scripts/lib 底下既有的共用 evaluator，產品端不新寫治理邏輯。
# 錯誤碼沿用 personal_memory_runtime 契約既有的 PMR_* 詞彙，讓產品與
# validator 講同一種語言。

require "json"
require "time"
require_relative "contract"
require_relative "store"

module OMOS
  class Runtime
    # 被治理層拒絕的寫入。code 是契約詞彙，detail 供人閱讀。
    class Rejected < StandardError
      attr_reader :code, :detail

      def initialize(code, detail = nil)
        @code = code
        @detail = detail
        super([code, detail].compact.join(": "))
      end
    end

    SURFACES = { cli: "LOCAL_CLI", mcp: "LOCAL_STDIO_MCP" }.freeze

    attr_reader :store

    def initialize(store)
      @store = store
    end

    def self.open(path)
      store = Store.open(path)
      store.migrate!
      new(store)
    end

    # --- 讀取路徑 --------------------------------------------------------
    #
    # capability_safety_floor.invariants.permission_before_retrieval：
    # 權限檢查必須發生在碰 store 之前，而且是第一步。

    def read_rows(surface:, binding: nil)
      authorize!(surface, binding)                 # ← 先做，且不碰 store
      rows = store.rows                            # ← 之後才讀
      journal(surface, "STORE_READ", Contract.read_path, binding, nil)
      rows
    end

    # --- bounded projection：B1 讀得到內容 ------------------------------
    #
    # 卡：CARD-PERSONAL-READ-BOUNDED-PROJECTION-20261001（OWNER_SIGNED）
    #
    # **這是「取出後 bounded projection」，不是 database-level row
    # authorization。** `store.rows` 會把所有列的 `resource_json` 取出並
    # parse，之後才在 Ruby 過濾。不可讀的列的內容**確實被取出過**，
    # 只是沒有回傳。
    #
    # 上一版（A-seam v1，已撤除）在交付包宣稱「不可讀的列連內容都不取」——
    # 那是假的。這一版只宣稱做得到的事。metadata-first Store seam 列在
    # CARD-PERSONAL-READ-AUTHORITY-DEFERRED 的 D4，有觸發條件。
    #
    # 過濾的用途是 **bounded integrity guard**：既有 row 與 install receipt
    # 都用 `(employee_owner_ref, tenant_id)` 這個 tuple，比對它防的是 store
    # 被汙染或誤併，**不是**多租戶隔離（本產品單一 owner、單一 tenant、單機，
    # 且有 invariant NO_REMOTE_PERSONAL_STORE_ACCESS_SURFACE）。
    #
    # `identity:` 收**完整的 tuple**，不拆成兩個參數——A-seam v1 只收
    # `owner:`，tenant 邊界就是這樣漏掉的。來源是 install receipt 的
    # `personal_identity`，由呼叫端讀本機檔案取得；**MCP tool schema 不得
    # 把這些欄位暴露成模型可填的參數**。
    # **真的呼叫 `read_rows`**，不是自己 `authorize!` ＋ `store.rows`。
    #
    # 第一版就是自己走一遍，結果繞過了 `read_rows` 的 `STORE_READ` journal——
    # B1／MCP 的所有讀取從 operation journal 消失，而且回歸仍然全綠，因為
    # 既有 oracle 只驗「已存在的 entry 合法」，不要求某次呼叫一定留下 entry。
    # 那是同一個根因第三次：**宣稱的事，斷言沒有真的去看**。
    #
    # tuple 先建（純驗證、不碰 store），再走 `read_rows`（授權→讀取→journal），
    # 最後才 projection。identity 不合法時不會留下 `STORE_READ`——
    # 沒有真的讀成功的事不該進 journal。
    def read_rows_projected(surface:, identity:, binding: nil)
      tuple = identity_tuple!(identity)
      read_rows(surface: surface, binding: binding)
        .select { |row| row_identity_matches?(row, tuple) }
    end

    # 兩欄必須齊備。**形狀不在這裡驗**——install 時 `normalized_identity`
    # 已用 `Inbox::OWNER_REF`／`TENANT_ID` 驗過，Runtime 再驗一次只會是第二
    # 份規則（而且 require Inbox 會形成循環）。這裡只擋「缺漏」，
    # 對應驗收 R4。
    def identity_tuple!(identity)
      unless identity.is_a?(Hash)
        raise Rejected.new("PMR_READ_IDENTITY_MISSING", identity.class.to_s)
      end

      owner = identity["employee_owner_ref"] || identity[:employee_owner_ref]
      tenant = identity["tenant_id"] || identity[:tenant_id]
      missing = []
      missing << "employee_owner_ref" if owner.nil? || owner.to_s.strip.empty?
      missing << "tenant_id" if tenant.nil? || tenant.to_s.strip.empty?
      unless missing.empty?
        raise Rejected.new("PMR_READ_IDENTITY_INCOMPLETE",
                           "install receipt 的 personal_identity 缺 #{missing.join("／")}")
      end

      { owner: owner.to_s.strip, tenant: tenant.to_s.strip }.freeze
    end

    # tuple 兩欄都要相符。任一欄缺漏或不符一律**不回**（fail closed）：
    # 一列沒寫 owner 或 tenant，代表它的歸屬沒有被宣告過，
    # 不代表「屬於任何人」。
    def row_identity_matches?(row, tuple)
      res = row[:resource]
      return false unless res.is_a?(Hash)

      res["employee_owner_ref"] == tuple[:owner] && res["tenant_id"] == tuple[:tenant]
    end

    # --- 寫入路徑 --------------------------------------------------------

    # materializer 用的建立路徑。
    #
    # **注意措辭**：這不是「只有 materializer 能走」——任何呼叫端都能自己填
    # `via: MATERIALIZER_VIA`。原始碼層的 method 級斷言（conformance_3a）
    # 守的是「產品碼裡不得出現第三個呼叫點」，不是執行期的阻擋。
    #
    # `write_row` 是公開入口，**不接受 PersonalMemoryRecord**（見下）。Record 的
    # 唯一合法來源是 Candidate → materializer，而 materializer 需要一條能真的
    # 寫進去的路。這支就是那條路，以 `via:` 做來源宣告。
    #
    # `via:` 不是安全機制——呼叫端當然可以自己填。真正的保護是 A3／A4：
    # materializer 會要求 receipt 解析得到、綁定正確、未被重放。這裡只負責
    # **讓「誰在寫 Record」在原始碼層看得見**，conformance 另有斷言檢查
    # 除了 materializer 與測試之外沒有第三個呼叫點。
    MATERIALIZER_VIA = :materializer

    def write_row_via(via:, kind:, resource:, idempotency_key:, surface:,
                      supersedes_ref: nil, binding: nil)
      unless via == MATERIALIZER_VIA
        raise Rejected.new("PMR_RECORD_WRITE_VIA_INVALID", via.inspect)
      end

      write_row_unchecked(kind: kind, resource: resource, idempotency_key: idempotency_key,
                          surface: surface, supersedes_ref: supersedes_ref, binding: binding)
    end

    # A1（CARD 待開）：**generic write 不得建立 PersonalMemoryRecord。**
    #
    # 修正前任何呼叫端都能自己組一份 Record，把 governance.verification_status
    # 與 acceptance_status 填成 PASS／ACCEPTED，再隨便填兩個 receipt ref
    # ——evaluator 只做 `present?`，不解析。repo 自己的 conformance_3a 就是
    # 這條路徑，而且當成**正常成功案例**在跑（見 test/support.rb 的 record_body）。
    #
    # Record 的唯一合法來源**應該**是 Candidate → verification → acceptance →
    # materializer。
    #
    # **現況**：generic `write_row` 已經擋住，但 `write_row_via` 仍可直接呼叫，
    # 而 receipt 只做 `present?` 不解析（evaluator:227/228/247/248）。
    # 所以 Record **還不是不可偽造的**——conformance_3a 有一條
    # 【已知缺口 A3 未完成】明確記錄這件事。A3／A4 完成後才談得上 fail closed。
    def write_row(kind:, resource:, idempotency_key:, surface:, supersedes_ref: nil, binding: nil)
      if kind == "PersonalMemoryRecord"
        raise Rejected.new("PMR_RECORD_REQUIRES_MATERIALIZER",
                           "PersonalMemoryRecord 只能由 Candidate → materializer 建立；" \
                           "generic write 不得直接產生正式記憶")
      end

      write_row_unchecked(kind: kind, resource: resource, idempotency_key: idempotency_key,
                          surface: surface, supersedes_ref: supersedes_ref, binding: binding)
    end

    def write_row_unchecked(kind:, resource:, idempotency_key:, surface:,
                            supersedes_ref: nil, binding: nil)
      authorize!(surface, binding)

      identity_field = Contract.row_identity_field(kind)
      raise Rejected.new("PMR_ROW_KIND_UNKNOWN", kind.to_s) if identity_field.nil?

      row_id = resource.is_a?(Hash) ? resource[identity_field] : nil
      raise Rejected, "PMR_ROW_RESOURCE_NOT_MAP" unless resource.is_a?(Hash)
      unless row_id.is_a?(String) && Contract.id_pattern(kind).match?(row_id)
        raise Rejected.new("PMR_ROW_ID_NOT_MATCHING_ID_TEMPLATE", row_id.inspect)
      end
      unless idempotency_key.is_a?(String) && !idempotency_key.strip.empty?
        raise Rejected, "PMR_IDEMPOTENCY_KEY_INVALID"
      end

      candidate = { "kind" => kind, "row_id" => row_id, "idempotency_key" => idempotency_key,
                    "resource" => resource }
      candidate["supersedes_ref"] = supersedes_ref if supersedes_ref
      canonical = JSON.generate(deep_sort(candidate))

      existing = store.row(row_id)
      unless existing.nil?
        # 逐欄相同的重放是合法 no-op；其餘任何差異都是就地改寫。
        raise Rejected, "PMR_IN_PLACE_ROW_OVERWRITE" unless existing[:canonical] == canonical

        journal(surface, "STORE_WRITE", Contract.write_path, binding, candidate)
        return { row_id: row_id, replayed: true }
      end

      seen_for_key = store.row_for_key(idempotency_key)
      if !seen_for_key.nil? && seen_for_key[:row_id] != row_id
        raise Rejected.new("PMR_IDEMPOTENT_REPLAY_CREATED_SECOND_ROW", seen_for_key[:row_id])
      end

      unless supersedes_ref.nil?
        target = store.row(supersedes_ref)
        raise Rejected.new("PMR_SUPERSEDES_TARGET_UNKNOWN", supersedes_ref) if target.nil?
        raise Rejected, "PMR_SUPERSEDES_TARGET_KIND_MISMATCH" unless target[:kind] == kind
        if store.rows.any? { |r| r[:supersedes_ref] == supersedes_ref }
          raise Rejected.new("PMR_SUPERSEDES_TARGET_ALREADY_SUPERSEDED", supersedes_ref)
        end
      end

      # 本體判定委派既有 resource evaluator；indexes 由**目前 store 裡已寫入
      # 的列**建出，因此 support_link_refs 必須解析到同一個 store 裡真的存在、
      # 且 target_ref 指回本列的 MemorySupportLink。
      problems = Contract.resource_problem(kind, resource, store.rows)
      raise Rejected.new("PMR_ROW_RESOURCE_FAILS_RESOURCE_CONTRACT", problems.first) unless problems.nil?

      # 判定全部通過，才開交易。
      store.transaction do
        store.db.execute(
          "INSERT INTO memory_rows (row_id, kind, idempotency_key, supersedes_ref, canonical, resource_json, created_at) " \
          "VALUES (?,?,?,?,?,?,?)",
          [row_id, kind, idempotency_key, supersedes_ref, canonical, JSON.generate(resource), now]
        )
      end
      journal(surface, "STORE_WRITE", Contract.write_path, binding, candidate)
      { row_id: row_id, replayed: false }
    end

    # --- closeout --------------------------------------------------------

    def commit_closeout(closeout:, surface:, binding: nil)
      authorize!(surface, binding)
      raise Rejected, "PMR_CLOSEOUT_NOT_MAP" unless closeout.is_a?(Hash)

      period_id = closeout["review_period_id"]
      unless period_id.is_a?(String) && !period_id.strip.empty?
        raise Rejected, "PMR_CLOSEOUT_REVIEW_PERIOD_ID_INVALID"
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
      { review_period_id: period_id, terminal: terminal }
    end

    # --- 證據：把 journal 還原成切片 1 validator 吃的 run 形狀 -----------
    #
    # 這是證據，不是保護。conformance 會另外以實際資料庫讀回、rollback 與
    # 重啟持久化確認，不只驗這份 journal。

    def operation_log
      migrations = store.migration_receipts.map do |receipt|
        { "surface" => "LOCAL_CLI", "kind" => "SCHEMA_MIGRATION", "path" => Contract.write_path,
          "transaction" => { "committed" => true }, "migration" => receipt }
      end
      recorded = store.journal.map do |(_, surface, kind, path_json, binding_json, payload_json)|
        op = { "surface" => surface, "kind" => kind, "path" => JSON.parse(path_json) }
        op["host_session_binding"] = JSON.parse(binding_json) if binding_json
        op["transaction"] = { "committed" => true } unless kind == "STORE_READ"
        payload = payload_json && JSON.parse(payload_json)
        case kind
        when "STORE_WRITE" then op["row"] = payload
        when "CLOSEOUT_COMMIT" then op["closeout"] = payload
        end
        op
      end
      operations = (migrations + recorded).each_with_index.map { |op, i| op.merge("op_seq" => i + 1) }
      {
        "store" => { "engine" => Contract.store_engine,
                     "journal_mode" => store.journal_mode.to_s.upcase,
                     "schema_version" => store.schema_version },
        "operations" => operations
      }
    end

    private

    def now = Time.now.utc.iso8601

    # 權限 seam：surface 合法性與 binding 形狀都在碰 store 之前判定。
    def authorize!(surface, binding)
      raise Rejected.new("PMR_SURFACE_FORBIDDEN", surface) if Contract.forbidden_surfaces.include?(surface)
      raise Rejected.new("PMR_SURFACE_NOT_IN_CLOSED_ENUM", surface) unless Contract.access_surfaces.include?(surface)

      if surface == SURFACES[:mcp]
        raise Rejected, "PMR_MCP_OPERATION_MISSING_HOST_BINDING" if binding.nil?
      elsif !binding.nil?
        raise Rejected, "PMR_CLI_OPERATION_CLAIMS_HOST_BINDING"
      end
      return if binding.nil?

      problem = Contract.binding_problem(binding)
      raise Rejected.new(problem) unless problem.nil?
    end

    def journal(surface, kind, path, binding, payload)
      store.db.execute(
        "INSERT INTO operation_journal (surface, kind, path_json, binding_json, payload_json, occurred_at) VALUES (?,?,?,?,?,?)",
        [surface, kind, JSON.generate(path), binding && JSON.generate(binding),
         payload && JSON.generate(payload), now]
      )
    end

    def deep_sort(obj)
      case obj
      when Hash then obj.keys.sort.each_with_object({}) { |k, acc| acc[k] = deep_sort(obj[k]) }
      when Array then obj.map { |v| deep_sort(v) }
      else obj
      end
    end
  end
end
