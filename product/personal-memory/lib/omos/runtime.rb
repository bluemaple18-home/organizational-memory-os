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
require_relative "presence"
require_relative "interview"
require_relative "verification"
require_relative "acceptance"
# review NO_GO P1-3：`build_record` 用 `ReviewQueue.period_for` 推 review_due_at，
# 但這裡原本沒 require 它。測試先 require 了 review_queue，於是遮住正式入口
# （MCP／CLI 載入鏈）會 NameError 崩潰的問題。又是一次「測試替產品補了依賴」。
require_relative "review_queue"
require_relative "recall"
require_relative "correction"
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

    def initialize(store, receipt_path: nil)
      @store = store
      @receipt_path = receipt_path
    end

    # 在場確認的開關要讀**這個 runtime 被告知的那份 receipt**。
    def presence_receipt_path
      @receipt_path || File.expand_path(Installer::RECEIPT_PATH)
    end

    # `receipt_path` 是**哪一份 install receipt** 決定在場確認的開關。
    #
    # 不給時退回 process `HOME` 下的那份。但**凡是知道 home 的呼叫端都必須
    # 傳** ——`Presence.enabled?` 原本只讀 process `HOME`，於是
    # `doctor --home <X>` 與 `cli --home <X>` 都會忽略 X 裡的設定，
    # 使用者在目標 home 明確開啟也不生效（2026-10-02 review P1）。
    #
    # 這與 `Doctor#presence_checks` 原本忽略自己 `product_root` 是同一類錯誤：
    # **用了全域路徑，而不是被告知的那個。**
    def self.open(path, receipt_path: nil)
      store = Store.open(path)
      store.migrate!
      new(store, receipt_path: receipt_path)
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

    # capture **之前**的授權入口。
    #
    # 為什麼需要一個具名的公開入口：`Inbox.import` 原本的順序是
    # 驗身分 → `EvidenceSnapshot.capture`（內容落磁碟）→ `write_row`
    # （第一次 `authorize!`）。也就是**授權發生在內容已經被快照之後**。
    #
    # CLI 走這條沒事（`LOCAL_CLI` 本來就不需要 binding），但 MCP capture
    # 會變成「先存下來再問准不准」。B2 因此需要一個能在 capture 前呼叫的
    # 授權入口，而且**不得在 B 線自己造**——那會是第二份 authority。
    #
    # `authorize!` 是 private，這支是它唯一的公開別名，不加任何新判定。
    def authorize_capture!(surface:, binding: nil)
      authorize!(surface, binding)
      nil
    end

    # --- 寫入路徑 --------------------------------------------------------

    # Record materialization 入口。**目前一律 fail closed。**
    #
    # Owner 裁決 2026-10-01：所有 `PersonalMemoryRecord` 建立一律回
    # `PMR_RECORD_MATERIALIZATION_UNAVAILABLE`。
    #
    # **沒有 receipt resolver，也沒有 materializer。** 這不是「有保護但成功
    # 路徑未驗證」——是這兩個東西還不存在。原本的 `write_row_via` ＋
    # `MATERIALIZER_VIA` 是一個**沒有 consumer 的 seam**：它讓 Record 寫得
    # 進去，而 receipt 只被 `present?` 檢查（evaluator:227/228/247/248），
    # 等於任何呼叫端都能自己宣告「已驗證、已接受」。已移除。
    #
    # 為什麼可以直接關掉：**產品裡沒有任何地方建立 Record。**
    # `lib/`／`exe/`／`skills/` 全域搜尋只有註解與錯誤訊息提到它，唯一真的
    # 建立的是測試。所以 fail closed 不會弄壞任何現有功能——Candidate
    # （存入）與 B 線都不受影響。
    #
    # 什麼時候會有真的 materializer：A6／E 方案定案、且 receipt issuance
    # 有真實 consumer 之後，A5＋A3＋A4 一起開卡。
    # 見 CARD-PERSONAL-READ-AUTHORITY-DEFERRED 的 D6。
    RECORD_UNAVAILABLE = "PMR_RECORD_MATERIALIZATION_UNAVAILABLE"

    # operation journal 的新事件（Owner 核准的最小擴充）。
    # **不得用既有 kind 偽裝** ——被拒的嘗試不是一次 commit。
    CLOSEOUT_REJECTED = "CLOSEOUT_REJECTED"

    def materialize_record(**)
      raise Rejected.new(RECORD_UNAVAILABLE,
                         "Record 需要 Candidate → verification → acceptance → " \
                         "materializer；receipt issuance 與 materializer 都尚未實作，" \
                         "因此目前無法建立任何 PersonalMemoryRecord")
    end

    # generic write 也走同一個答案（由 `write_row_unchecked` 的 guard 負責）。
    # **不區分「入口用錯」與「功能不存在」**——區分會暗示其中一條路走得通。
    #
    # 這裡**刻意不再放第二個 guard**：變異證明它是冗餘的（拿掉之後仍然擋得住，
    # 因為最深入口還在擋）。兩個 guard 會讓人以為兩個都承重，而實際上只有
    # 深的那個是。
    def write_row(kind:, resource:, idempotency_key:, surface:, supersedes_ref: nil, binding: nil)
      write_row_unchecked(kind: kind, resource: resource, idempotency_key: idempotency_key,
                          surface: surface, supersedes_ref: supersedes_ref, binding: binding)
    end

    # **最深的共用入口，guard 放這裡。**
    #
    # 上一版只在 `write_row` 與 `materialize_record` 擋，但這支是 public，
    # 外部呼叫端可以直接繞過兩者寫進偽造 Record——review 當場實測落地成功。
    # 「所有 Record 建立一律 fail closed」因此不成立。
    #
    # 教訓：宣稱「所有 X」時要**從程式碼枚舉真正的入口**，不是從記憶裡列。
    # conformance 另有結構性斷言：Runtime 每一個收 `kind:` 的 public method
    # 都必須拒絕 Record——第四個入口出現時會自動轉紅。
    def write_row_unchecked(kind:, resource:, idempotency_key:, surface:,
                            supersedes_ref: nil, binding: nil)
      materialize_record if kind == "PersonalMemoryRecord"
      # **VerificationReceipt 不得由呼叫端寫入。**
      #
      # 契約的 `forbidden` 明列 `caller_supplied_verification_status` 與
      # `caller_supplied_issued_by`，而 `status_derivation_rule`（status 必須
      # 與自己的 checks 一致）是 prose 規則——`ResourceEvaluator` 只做通用的
      # required_fields／forbidden 判定，**不會**檢查那條一致性。
      #
      # 所以如果這條 public 路徑放 receipt 過去，任何呼叫端都能寫一張
      # 「一條假 PASS check ＋ verification_status=PASS」的 receipt，
      # 那正是契約設這個 resource 要防的 nominal receipt。
      #
      # 真正的發行路徑是 `verify_candidate!`，它呼叫 private 的 `insert_row!`。
      reject_caller_issued_receipt! if kind == Verification::KIND
      # review NO_GO P1-1：上一版只定義了 `reject_caller_issued_acceptance!`
      # 卻**從來沒有呼叫它**，而我的測試只呼叫 `Contract.resource_problem`、
      # 沒走 `write_row`，所以綠燈完全沒覆蓋這條路。實測可用
      # `issued_by=CALLER_FORGED` 直接寫進一張 ACCEPTED 的確認紀錄。
      #
      # 教訓與 A1/A2 當年同一條：**斷言要走正式入口**，否則擋的是測試自己
      # 捏的那條路，不是產品的那條。
      reject_caller_issued_acceptance! if kind == Acceptance::KIND
      # 同一條理由：`resulting_record_status` 由 correction_kind 依契約映射，
      # 而那條一致性是 prose 規則——若讓 receipt 走 public generic write，
      # 呼叫端可以寫一張「AMEND 卻宣稱 INVALIDATED」的 receipt。
      reject_caller_issued_supersession! if kind == Correction::RECEIPT_KIND
      authorize!(surface, binding)

      insert_row!(kind: kind, resource: resource, idempotency_key: idempotency_key,
                  surface: surface, supersedes_ref: supersedes_ref, binding: binding)
    end

    # 真正的寫入。**private**：授權與 kind guard 都在 `write_row_unchecked`，
    # 而 receipt 的發行路徑需要繞過那個 guard（它本來就是 runtime 發的），
    # 所以插入邏輯收在這裡，只有 Runtime 自己呼叫得到。
    private def insert_row!(kind:, resource:, idempotency_key:, surface:,
                            supersedes_ref: nil, binding: nil)
      prepared = prepare_row!(kind: kind, resource: resource,
                              idempotency_key: idempotency_key,
                              supersedes_ref: supersedes_ref)
      commit_prepared!([prepared], surface: surface, binding: binding).first
    end

    # review NO_GO P1-4b：AcceptanceReceipt、複製的 support links、Record
    # 原本分三次 `insert_row!` 各自開交易，所以中途失敗會留下半套狀態
    # （實測 acceptance=1 record=0）。現在判定仍然全部發生在交易之外、之前
    # ——那是 Owner 的核心約束，不能動——但**落地收成一次交易**。
    #
    # 關鍵細節：Record 的 `support_link_refs` 必須解析到 store 裡真的存在的
    # link，而那些 link 這時還沒落地。所以 `pending` 會被一起餵進
    # `Contract.resource_problem` 的 indexes，讓 Record 能對著「即將一起落地
    # 的那批列」被判定。
    private def prepare_row!(kind:, resource:, idempotency_key:, supersedes_ref: nil,
                             pending: [])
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

        return { row_id: row_id, kind: kind, canonical: canonical, resource: resource,
                 idempotency_key: idempotency_key, supersedes_ref: supersedes_ref,
                 candidate: candidate, replayed: true }
      end

      if pending.any? { |x| x[:row_id] == row_id }
        raise Rejected.new("PMR_IN_PLACE_ROW_OVERWRITE", row_id)
      end

      seen_for_key = store.row_for_key(idempotency_key)
      if !seen_for_key.nil? && seen_for_key[:row_id] != row_id
        raise Rejected.new("PMR_IDEMPOTENT_REPLAY_CREATED_SECOND_ROW", seen_for_key[:row_id])
      end
      clash = pending.find { |x| x[:idempotency_key] == idempotency_key && x[:row_id] != row_id }
      raise Rejected.new("PMR_IDEMPOTENT_REPLAY_CREATED_SECOND_ROW", clash[:row_id]) if clash

      rows_for_judgement = store.rows + pending.reject { |x| x[:replayed] }.map do |x|
        { row_id: x[:row_id], kind: x[:kind], resource: x[:resource],
          supersedes_ref: x[:supersedes_ref], canonical: x[:canonical] }
      end

      unless supersedes_ref.nil?
        target = rows_for_judgement.find { |r| r[:row_id] == supersedes_ref }
        raise Rejected.new("PMR_SUPERSEDES_TARGET_UNKNOWN", supersedes_ref) if target.nil?
        raise Rejected, "PMR_SUPERSEDES_TARGET_KIND_MISMATCH" unless target[:kind] == kind
        if rows_for_judgement.any? { |r| r[:supersedes_ref] == supersedes_ref }
          raise Rejected.new("PMR_SUPERSEDES_TARGET_ALREADY_SUPERSEDED", supersedes_ref)
        end
      end

      # 本體判定委派既有 resource evaluator。indexes 由 store 已有的列**加上
      # 即將一起落地的那批**建出，因此 support_link_refs 仍然必須解析到真的
      # 存在（或同一批正在落地）的 MemorySupportLink，且 target_ref 指回本列。
      problems = Contract.resource_problem(kind, resource, rows_for_judgement)
      raise Rejected.new("PMR_ROW_RESOURCE_FAILS_RESOURCE_CONTRACT", problems.first) unless problems.nil?

      { row_id: row_id, kind: kind, canonical: canonical, resource: resource,
        idempotency_key: idempotency_key, supersedes_ref: supersedes_ref,
        candidate: candidate, replayed: false }
    end

    # 一次交易落地。**判定已經在這之前全部做完**，這裡只寫。
    private def commit_prepared!(prepared, surface:, binding:)
      fresh = prepared.reject { |x| x[:replayed] }
      unless fresh.empty?
        stamp = now
        store.transaction do
          fresh.each do |x|
            store.db.execute(
              "INSERT INTO memory_rows (row_id, kind, idempotency_key, supersedes_ref, canonical, resource_json, created_at) " \
              "VALUES (?,?,?,?,?,?,?)",
              [x[:row_id], x[:kind], x[:idempotency_key], x[:supersedes_ref],
               x[:canonical], JSON.generate(x[:resource]), stamp]
            )
          end
        end
      end

      prepared.map do |x|
        journal(surface, "STORE_WRITE", Contract.write_path, binding, x[:candidate])
        { row_id: x[:row_id], replayed: x[:replayed] }
      end
    end

    # --- 查核（A5 ＋ A3，Owner 裁決 2026-10-05「選 A」）-------------------

    RECEIPT_CALLER_ISSUED = "PMR_VERIFICATION_RECEIPT_CALLER_ISSUED"
    CANDIDATE_UNKNOWN = "PMR_VERIFICATION_SUBJECT_UNKNOWN"
    RECEIPT_SELF_INCONSISTENT = "PMR_VERIFICATION_RECEIPT_SELF_INCONSISTENT"

    def reject_caller_issued_receipt!
      raise Rejected.new(RECEIPT_CALLER_ISSUED,
                         "VerificationReceipt 只能由 Runtime 的查核路徑發行；" \
                         "verification_status 與 issued_by 都不得由呼叫端提供")
    end

    # 對一筆 candidate 跑查核，發一張 receipt。
    #
    # **順序**：授權 → 讀（journal）→ 跑 check → 推導 status → 寫 receipt。
    # status 由 checks 推導，`issued_by` 由 Runtime 填自己的 surface——
    # 兩者都不收呼叫端的值。
    def verify_candidate!(candidate_ref:, surface:, binding: nil)
      authorize!(surface, binding)

      rows = read_rows(surface: surface, binding: binding)
      row = rows.find { |r| r[:row_id] == candidate_ref && r[:kind] == Verification::SUBJECT_KIND }
      raise Rejected.new(CANDIDATE_UNKNOWN, candidate_ref.to_s) if row.nil?

      candidate = row[:resource]
      checks = Verification.run_checks(candidate: candidate, rows: rows)
      checks += Verification.resolve_evidence_checks(
        candidate: candidate, rows: rows, resolver: evidence_resolver
      )

      # receipt_id 由「candidate ＋ checks」推導，與 capture 那四個 ref
      # 用同一個確定性產生器。見 EvidenceSnapshot#verification_receipt_ref。
      digest = EvidenceSnapshot.digest_of(
        JSON.generate([candidate["candidate_id"], deep_sort(checks)])
      )
      receipt_id = EvidenceSnapshot.verification_receipt_ref(digest)

      # review NO_GO P1-4a：id 的 digest **不含** `issued_at`，但列的 canonical
      # 含它。所以隔一秒重新查核會算出同一個 id、不同的內容 →
      # `PMR_IN_PLACE_ROW_OVERWRITE`。先前那條「重放是 idempotent」的測試會綠，
      # 純粹因為它跑在同一秒內。
      #
      # 修法是**重放既有那張**：同一筆 candidate、同樣的 checks，結論就是同一
      # 張憑證，它的 `issued_at` 是第一次查核的時刻——那才是事實。
      existing = rows.find { |r| r[:row_id] == receipt_id && r[:kind] == Verification::KIND }
      return existing[:resource] unless existing.nil?

      receipt = {
        "receipt_id" => receipt_id,
        "tenant_id" => candidate["tenant_id"],
        "employee_owner_ref" => candidate["employee_owner_ref"],
        "subject_candidate_ref" => candidate["candidate_id"],
        "verification_status" => Verification.status_for(checks),
        "checks" => checks,
        "issued_by" => SURFACES.fetch(surface, surface.to_s),
        "issued_at" => now
      }

      # 自我一致性：發出去之前先用消費端那支解析器驗自己。
      # 這樣「發行端與消費端用不同判準」不可能發生。
      problem = Verification.receipt_problem(receipt, candidate: candidate)
      raise Rejected.new(RECEIPT_SELF_INCONSISTENT, problem) unless problem.nil?

      insert_row!(kind: Verification::KIND, resource: receipt,
                  idempotency_key: "verify:#{receipt["receipt_id"]}",
                  surface: surface, binding: binding)

      receipt
    end

    # 把 receipt 讀回來並**解析**（A3：不是 present?）。
    # 回傳 receipt 本體；解析不過就 raise，呼叫端拿不到半套結果。
    def resolve_verification_receipt!(receipt_ref:, candidate_ref:, surface:, binding: nil)
      rows = read_rows(surface: surface, binding: binding)
      row = rows.find { |r| r[:row_id] == receipt_ref && r[:kind] == Verification::KIND }
      raise Rejected.new("PMR_VERIFICATION_RECEIPT_UNKNOWN", receipt_ref.to_s) if row.nil?

      cand = rows.find { |r| r[:row_id] == candidate_ref && r[:kind] == Verification::SUBJECT_KIND }
      raise Rejected.new(CANDIDATE_UNKNOWN, candidate_ref.to_s) if cand.nil?

      problem = Verification.receipt_problem(row[:resource], candidate: cand[:resource])
      raise Rejected.new("PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT", problem) unless problem.nil?

      row[:resource]
    end

    # evidence 是否真的解析得到。讀檔案系統，所以留在 Runtime，
    # 不放進純函式的 Verification 模組。
    # review NO_GO P1-5：上一版只解析 `evidence_ref`，`source_anchor_ref` 只驗
    # 非空與 URN 外形，所以把 anchor 換成不存在的值仍然得到 PASS。契約的
    # `required_support.must_resolve_to` 寫的是 **RawEvidenceEnvelope ＋
    # SourceAnchor 兩者**，所以那條 check 當時沒有做到它宣稱的事。
    #
    # 現在要求三件事同時成立：evidence 與 anchor 解析到**同一份** envelope、
    # 而且 `source_anchor_profile` 與 link 上宣稱的相同。只比對其中一個，
    # 會讓「拿 A 的證據搭 B 的 anchor」通過。
    def evidence_resolver
      lambda do |link|
        evidence_ref = link.is_a?(Hash) ? link["evidence_ref"] : link
        anchor_ref = link.is_a?(Hash) ? link["source_anchor_ref"] : nil
        profile = link.is_a?(Hash) ? link["source_anchor_profile"] : nil
        unless evidence_ref.is_a?(String) && !evidence_ref.empty?
          return [false, "evidence_ref 缺"]
        end

        env = envelope_for(evidence_ref)
        return [false, "找不到 evidence_ref 對應的 envelope"] if env.nil?

        unless env["source_anchor_ref"] == anchor_ref
          return [false, "envelope 的 source_anchor_ref 與 link 宣稱的不符" \
                         "（link=#{anchor_ref.to_s[-12..].inspect}）"]
        end
        unless profile.nil? || env["source_anchor_profile"] == profile
          return [false, "envelope 的 source_anchor_profile=" \
                         "#{env["source_anchor_profile"].inspect} 與 link 的 #{profile.inspect} 不符"]
        end

        [true, "evidence 與 source anchor 解析到同一份 envelope（profile #{profile}）"]
      end
    end

    # 更正證據用的 resolver。
    #
    # **刻意與 `evidence_resolver` 分開，不用「key 在不在」隱式切換模式。**
    # support link 的那支要求 evidence 與 anchor 指向同一份 envelope；
    # 更正證據只是一個 evidence ref，沒有 anchor 宣稱可以交叉比對，
    # 所以解析的定義不同。用同一支再靠參數形狀分流，下一個讀的人會以為
    # 更正也驗了 anchor——而它沒有。
    def evidence_only_resolver
      lambda do |input|
        ref = input.is_a?(Hash) ? input["evidence_ref"] : input
        return [false, "evidence_ref 缺"] unless ref.is_a?(String) && !ref.empty?

        envelope_for(ref).nil? ? [false, "找不到對應的 evidence envelope"]
                              : [true, "evidence envelope 解析到"]
      end
    end

    private def envelope_for(evidence_ref)
      dir = EvidenceSnapshot.root(store.path)
      return nil unless Dir.exist?(dir)

      Dir.children(dir).each do |d|
        path = File.join(dir, d, EvidenceSnapshot::ENVELOPE)
        next unless File.file?(path)

        env = begin
          JSON.parse(File.read(path))
        rescue StandardError
          next
        end
        return env if env["evidence_ref"] == evidence_ref
      end
      nil
    end

    # --- 你確認 ＋ 轉換（A6 ＋ A4，Owner 裁決 2026-10-05「選 A」）---------

    RECORD_KIND = "PersonalMemoryRecord"
    ACCEPTANCE_CALLER_ISSUED = "PMR_ACCEPTANCE_RECEIPT_CALLER_ISSUED"
    ACCEPTANCE_NOT_GIVEN = "PMR_ACCEPTANCE_NOT_GIVEN"
    ACCEPTANCE_REQUESTED = "ACCEPTANCE_REQUESTED"
    ACCEPTANCE_WITHOUT_REQUEST = "PMR_ACCEPTANCE_WITHOUT_RECORDED_REQUEST"
    RECORD_GATE_UNSATISFIED = "PMR_RECORD_CREATION_GATE_UNSATISFIED"

    def reject_caller_issued_acceptance!
      raise Rejected.new(ACCEPTANCE_CALLER_ISSUED,
                         "AcceptanceReceipt 只能由 Runtime 的確認路徑發行；" \
                         "issued_by 不得由呼叫端提供")
    end

    # 要問使用者的那句話。**AI 先查核、展示內容，才問**（Owner 的 S9 順序）。
    #
    # 這支會先解析查核憑證：查核沒 PASS 就連問都不該問，否則等於請使用者
    # 為一個還沒查核過的東西背書。
    def acceptance_question(candidate_ref:, verification_receipt_ref:, surface:, binding: nil)
      rows = read_rows(surface: surface, binding: binding)
      candidate = candidate_row!(rows, candidate_ref)[:resource]
      receipt = verification_row!(rows, verification_receipt_ref, candidate)

      unless receipt["verification_status"] == "PASS"
        raise Rejected.new("PMR_VERIFICATION_NOT_PASSED",
                           "查核結果是 #{receipt["verification_status"]}，不得請使用者確認升格")
      end

      question = Acceptance.question_for(candidate)

      # review NO_GO P1-2：上一版沒有留下任何「問過了」的痕跡，所以呼叫端
      # 可以自己組一個含 candidate ref 的 question 直接 accept，完全跳過
      # 「查核 → 展示 → 逐筆問」。現在把正式問句記進 operation journal，
      # `accept_candidate!` 必須對得上它。
      #
      # **這只堵住跳步，不證明是真人回答的。** 留痕的是同一個 runtime，
      # 模型可以先 request 再自己答。它證明的是「正式問句被送出去了」，
      # 不是「有人回答了」——契約的 `request_is_not_proof_of_a_human_rule`
      # 把這件事寫明，不假裝。
      journal(surface, ACCEPTANCE_REQUESTED, Contract.requested_path, binding,
              { "subject_candidate_ref" => candidate["candidate_id"],
                "verification_receipt_ref" => receipt["receipt_id"],
                "question" => question })

      { "question" => question,
        "candidate_ref" => candidate["candidate_id"],
        "verification_receipt_ref" => receipt["receipt_id"],
        # 展示給使用者看的內容本身——「展示要採納的內容」那一步。
        "content" => candidate.dig("content", "statement_or_structured_content"),
        "memory_kind" => candidate["memory_kind"],
        "checks" => receipt["checks"] }
    end

    # 這一筆的正式問句有沒有被送出去過，而且與現在要記的答覆對得上。
    private def acceptance_request!(candidate:, verification:, question:)
      # `operation_log` 回的是 `{"store" =>, "operations" =>}`，不是陣列。
      asked = operation_log.fetch("operations", [])
                           .select { |op| op["kind"] == ACCEPTANCE_REQUESTED }
                           .filter_map { |op| op["request"] }
      hit = asked.find do |r|
        r["subject_candidate_ref"] == candidate["candidate_id"] &&
          r["verification_receipt_ref"] == verification["receipt_id"] &&
          r["question"] == question
      end
      return hit unless hit.nil?

      raise Rejected.new(ACCEPTANCE_WITHOUT_REQUEST,
                         "沒有這一筆的 ACCEPTANCE_REQUESTED 紀錄，或問句與當時送出的不是同一句；" \
                         "必須先經過「查核 → 展示 → 逐筆問」")
    end

    # 使用者答覆之後。**明確同意才升格。**
    #
    # 回傳 `{ acceptance:, record: }`；拒絕或未同意時 `record` 是 nil，
    # 而 candidate 原封不動留在 store 裡當提案——Owner 的
    # 「沒回答或拒絕，就保留為提案」在這裡是結構性的：
    # 沒有任何一條路徑會在 decision != ACCEPTED 時產生 Record。
    def accept_candidate!(candidate_ref:, verification_receipt_ref:, consent:,
                          surface:, binding: nil)
      authorize!(surface, binding)
      rows = read_rows(surface: surface, binding: binding)
      candidate = candidate_row!(rows, candidate_ref)[:resource]
      receipt = verification_row!(rows, verification_receipt_ref, candidate)

      problem = Acceptance.problem(consent, candidate: candidate)
      raise Rejected.new(ACCEPTANCE_NOT_GIVEN, problem) unless problem.nil?

      # 必須對得上先前送出的正式問句（P1-2）。
      acceptance_request!(candidate: candidate, verification: receipt,
                          question: consent["question"])

      acceptance_ref = EvidenceSnapshot.acceptance_receipt_ref(
        EvidenceSnapshot.digest_of(JSON.generate(
          [candidate["candidate_id"], receipt["receipt_id"],
           consent["decision"], consent["answer"]]
        ))
      )
      # 與 P1-4a 同一個理由：同樣的答覆就是同一張確認紀錄，
      # `issued_at` 保留第一次的。
      prior = rows.find { |r| r[:row_id] == acceptance_ref && r[:kind] == Acceptance::KIND }
      unless prior.nil?
        existing_record = rows.find do |r|
          r[:kind] == RECORD_KIND && r[:resource]["origin_candidate_ref"] == candidate["candidate_id"]
        end
        return { acceptance: prior[:resource], record: existing_record&.fetch(:resource) }
      end

      acceptance = {
        "acceptance_ref" => acceptance_ref,
        "tenant_id" => candidate["tenant_id"],
        "employee_owner_ref" => candidate["employee_owner_ref"],
        "subject_candidate_ref" => candidate["candidate_id"],
        "verification_receipt_ref" => receipt["receipt_id"],
        "question" => consent["question"],
        "answer" => consent["answer"],
        "decided_by" => Acceptance::DECIDED_BY,
        "decision" => consent["decision"],
        "issued_by" => SURFACES.fetch(surface, surface.to_s),
        "issued_at" => now
      }

      self_check = Acceptance.receipt_problem(acceptance, candidate: candidate,
                                                          verification_receipt: receipt)
      raise Rejected.new("PMR_ACCEPTANCE_RECEIPT_SELF_INCONSISTENT", self_check) unless self_check.nil?

      prepared = [prepare_row!(kind: Acceptance::KIND, resource: acceptance,
                               idempotency_key: "accept:#{acceptance["acceptance_ref"]}")]

      # **拒絕也留痕，但不升格。** 留痕是因為「問過了、被拒了」本身是事實；
      # 不升格是因為 decision 不是 ACCEPTED。
      unless Acceptance.accepted?(consent)
        commit_prepared!(prepared, surface: surface, binding: binding)
        return { acceptance: acceptance, record: nil }
      end

      # review NO_GO P1-4b：確認紀錄、Record 自己的 support links、Record
      # 三者必須一起落地或一起不落地。先全部判定完（在交易之外），再一次 commit。
      record, prepared = prepare_record!(candidate: candidate, verification: receipt,
                                         acceptance: acceptance, rows: rows,
                                         prepared: prepared)
      commit_prepared!(prepared, surface: surface, binding: binding)
      { acceptance: acceptance, record: record }
    end

    private def candidate_row!(rows, ref)
      row = rows.find { |r| r[:row_id] == ref && r[:kind] == Verification::SUBJECT_KIND }
      raise Rejected.new(CANDIDATE_UNKNOWN, ref.to_s) if row.nil?

      row
    end

    private def verification_row!(rows, ref, candidate)
      row = rows.find { |r| r[:row_id] == ref && r[:kind] == Verification::KIND }
      raise Rejected.new("PMR_VERIFICATION_RECEIPT_UNKNOWN", ref.to_s) if row.nil?

      problem = Verification.receipt_problem(row[:resource], candidate: candidate)
      raise Rejected.new("PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT", problem) unless problem.nil?

      row[:resource]
    end

    # 唯一一條建立 Record 的路徑。**private**，而且只有 `accept_candidate!`
    # 呼叫得到；generic write 仍然一律被 `materialize_record` 擋死。
    #
    # Record 要自己的 support link：契約的 `validate_support_refs` 要求
    # link 的 `target_ref` 等於它支撐那一列的 id，所以不能沿用 candidate 的。
    # 新 link 把 evidence／anchor 原樣帶過來——證據沒變，只是多一個被支撐者。
    #
    # 這支**只判定、不落地**（P1-4b）：回傳 record 與整批 prepared，
    # 由呼叫端一次 commit。
    private def prepare_record!(candidate:, verification:, acceptance:, rows:, prepared:)
      digest = EvidenceSnapshot.digest_of(JSON.generate(
        [candidate["candidate_id"], verification["receipt_id"], acceptance["acceptance_ref"]]
      ))
      record_id = EvidenceSnapshot.record_ref(digest)

      links = rows.select { |r| r[:kind] == Verification::LINK_KIND }
                  .map { |r| r[:resource] }
                  .select { |l| l.is_a?(Hash) && l["target_ref"] == candidate["candidate_id"] }

      new_link_refs = links.map do |link|
        copy = link.merge(
          "link_id" => EvidenceSnapshot.link_ref(
            EvidenceSnapshot.digest_of("#{record_id}:#{link["link_id"]}")
          ),
          "target_ref" => record_id
        )
        prepared << prepare_row!(kind: Verification::LINK_KIND, resource: copy,
                                 idempotency_key: "record-link:#{copy["link_id"]}",
                                 pending: prepared)
        copy["link_id"]
      end

      record = build_record(candidate: candidate, verification: verification,
                            acceptance: acceptance, record_id: record_id,
                            support_link_refs: new_link_refs)

      prepared << prepare_row!(kind: RECORD_KIND, resource: record,
                               idempotency_key: "record:#{record_id}",
                               pending: prepared)
      [record, prepared]
    end

    # Record 的本體。
    #
    # `candidate_snapshot` 是**materializer 依它解析到的憑證斷言的狀態**，
    # 不是去改 candidate 那一列。append-only 的 store 裡，candidate 列上的
    # `candidate_status` 是建立當時的事實；「現在被接受了」這件事由憑證鏈
    # 表達，snapshot 把那個結論記在 Record 上。
    #
    # governance 的 ownership_mode／visibility_scope **原樣沿用 candidate**。
    # 那兩個值目前用的是 fixture 那一套詞彙（EMPLOYEE_OWNED／EMPLOYEE_PRIVATE）
    # 而不是 ownership_visibility_contract 那一套——那是
    # CARD-VISIBILITY-FIELD-SEMANTICS-CLEANUP 待 Owner 裁決的事，
    # **本卡不順手改**，否則新舊列會用兩套不同的值。
    private def build_record(candidate:, verification:, acceptance:, record_id:,
                             support_link_refs:)
      g = candidate["governance"] || {}
      created = now
      # review_due_at 用產品既有的週期推導，不自己發明 cadence。
      next_period = ReviewQueue.period_for(Time.now.utc + (7 * 24 * 60 * 60))

      { "record_id" => record_id,
        "tenant_id" => candidate["tenant_id"],
        "employee_owner_ref" => candidate["employee_owner_ref"],
        "origin_candidate_ref" => candidate["candidate_id"],
        "memory_kind" => candidate["memory_kind"],
        "content" => candidate["content"],
        "applicability" => candidate["applicability"],
        "validity_interval" => candidate["validity_interval"],
        "support_link_refs" => support_link_refs,
        "provenance" => candidate["provenance"],
        "candidate_snapshot" => {
          "candidate_status" => "ACCEPTED_FOR_RECORD",
          "verification_status" => verification["verification_status"],
          "acceptance_status" => "ACCEPTED"
        },
        "governance" => {
          "ownership_mode" => g["ownership_mode"],
          "visibility_scope" => g["visibility_scope"],
          "sensitivity" => g["sensitivity"],
          "acl_ref" => g["acl_ref"],
          "verification_status" => verification["verification_status"],
          "acceptance_status" => "ACCEPTED",
          "verification_receipt_ref" => verification["receipt_id"],
          "personal_acceptance_ref" => acceptance["acceptance_ref"],
          # freshness 記的是**最後一次查核的時刻**——事實，不是新詞彙。
          "freshness" => verification["issued_at"],
          "review_due_at" => next_period[:scheduled_anchor_at],
          "conflict_refs" => [],
          # 新列沒有前身。必填欄位不能是 nil（通用檢查把 nil 視為缺），
          # 所以用空陣列表達「沒有」，與同組的 conflict_refs 同形。
          "supersedes" => [],
          "superseded_by" => [],
          # 上游 permission-retention-deletion 的五個值之一，新列是 RETAINED。
          "retention_state" => "RETAINED"
        },
        "chronology" => {
          "created_at" => created,
          "effective_from" => candidate.dig("validity_interval", "effective_from") || created
        },
        "record_status" => "ACTIVE" }
    end

    # --- 改掉記錯的（SSP-293 correction_flow）-----------------------------

    CORRECTION_PROPOSAL_INVALID = "PMR_CORRECTION_PROPOSAL_INVALID"
    CORRECTION_PROPOSAL_UNKNOWN = "PMR_CORRECTION_PROPOSAL_UNKNOWN"
    CORRECTION_CALLER_ISSUED = "PMR_SUPERSESSION_RECEIPT_CALLER_ISSUED"
    CORRECTION_NOT_ACCEPTED = "PMR_CORRECTION_NOT_ACCEPTED"
    CORRECTION_TARGET_NOT_EFFECTIVE = "PMR_CORRECTION_TARGET_NOT_EFFECTIVE"

    def reject_caller_issued_supersession!
      raise Rejected.new(CORRECTION_CALLER_ISSUED,
                         "MemorySupersessionReceipt 只能由 Runtime 的更正路徑發行；" \
                         "resulting_record_status 由 correction_kind 依契約映射，" \
                         "不得由呼叫端提供")
    end

    # 第一步：提出更正。**只是提案，什麼都還沒生效。**
    def propose_correction!(target_record_ref:, correction_kind:, evidence_refs:,
                            surface:, binding: nil)
      authorize!(surface, binding)
      rows = read_rows(surface: surface, binding: binding)
      target = rows.find { |r| r[:row_id] == target_record_ref && r[:kind] == RECORD_KIND }
      raise Rejected.new("PMR_CORRECTION_TARGET_UNKNOWN", target_record_ref.to_s) if target.nil?

      # 已經作廢／被取代的那筆不得再被提案更正。
      assert_target_effective!(rows, target_record_ref)

      record = target[:resource]
      created = now
      proposal = {
        "proposal_id" => EvidenceSnapshot.correction_proposal_ref(
          EvidenceSnapshot.digest_of(JSON.generate(
            [target_record_ref, correction_kind, Array(evidence_refs).sort]
          ))
        ),
        "tenant_id" => record["tenant_id"],
        "employee_owner_ref" => record["employee_owner_ref"],
        "target_record_ref" => target_record_ref,
        "correction_kind" => correction_kind,
        "correction_evidence_refs" => Array(evidence_refs),
        "proposed_by" => record["employee_owner_ref"],
        "chronology" => { "created_at" => created }
      }

      problem = Correction.proposal_problem(proposal, rows: rows)
      raise Rejected.new(CORRECTION_PROPOSAL_INVALID, problem) unless problem.nil?

      # 同樣的提案重放是 idempotent（內容位址）。
      existing = rows.find { |r| r[:row_id] == proposal["proposal_id"] }
      return existing[:resource] unless existing.nil?

      insert_row!(kind: Correction::PROPOSAL_KIND, resource: proposal,
                  idempotency_key: "correction:#{proposal["proposal_id"]}",
                  surface: surface, binding: binding)
      proposal
    end

    # 更正自己的查核。
    #
    # `correction_flow.steps` 是 CORRECTION_PROPOSAL → **VERIFY** → ACCEPT，
    # 所以查的是提案與它的證據，subject 是提案本身（契約的
    # `VerificationReceipt.subject_allowed_kinds` 把這兩種 subject 封閉列出）。
    #
    # 一開始我想重用「原本那筆 candidate 的查核憑證」，但那張 receipt 的
    # subject 是 candidate，拿來當更正的依據會被 evaluator 判成重放——
    # **那個拒絕是對的**：更正有沒有證據，與原記憶當初有沒有證據是兩件事。
    def verify_correction!(proposal_ref:, surface:, binding: nil)
      authorize!(surface, binding)
      rows = read_rows(surface: surface, binding: binding)
      proposal = correction_proposal!(rows, proposal_ref)

      checks = Verification.run_correction_checks(
        proposal: proposal, rows: rows, resolver: evidence_only_resolver
      )
      receipt_id = EvidenceSnapshot.verification_receipt_ref(
        EvidenceSnapshot.digest_of(JSON.generate([proposal_ref, deep_sort(checks)]))
      )
      existing = rows.find { |r| r[:row_id] == receipt_id && r[:kind] == Verification::KIND }
      return existing[:resource] unless existing.nil?

      receipt = {
        "receipt_id" => receipt_id,
        "tenant_id" => proposal["tenant_id"],
        "employee_owner_ref" => proposal["employee_owner_ref"],
        "subject_candidate_ref" => proposal["proposal_id"],
        "verification_status" => Verification.status_for(checks),
        "checks" => checks,
        "issued_by" => SURFACES.fetch(surface, surface.to_s),
        "issued_at" => now
      }
      problem = Verification.receipt_problem(receipt)
      raise Rejected.new(RECEIPT_SELF_INCONSISTENT, problem) unless problem.nil?

      insert_row!(kind: Verification::KIND, resource: receipt,
                  idempotency_key: "verify:#{receipt_id}",
                  surface: surface, binding: binding)
      receipt
    end

    # 第二步：要問使用者的那句話。**查核沒 PASS 就不該問。**
    #
    # 更正走的是**同一套**查核與確認（契約的 gate 就是那兩個 ref），
    # 所以這裡重用 `verify_candidate!` 的那條路——不另造第二套。
    # 查核的對象是**提案的 target record 當初那筆 candidate**，因為證據鏈
    # 掛在 candidate 上；record 自己沒有 support link 以外的可查核物。
    def correction_question(proposal_ref:, verification_receipt_ref:, surface:, binding: nil)
      rows = read_rows(surface: surface, binding: binding)
      proposal = correction_proposal!(rows, proposal_ref)
      record = rows.find { |r| r[:row_id] == proposal["target_record_ref"] }[:resource]
      # subject 比對與 PASS 判定都在 journal 之前——被拒時不得留下
      # ACCEPTANCE_REQUESTED（那會讓之後的 apply 找得到一筆不該存在的紀錄）。
      correction_verification!(rows, verification_receipt_ref, proposal)
      assert_target_effective!(rows, proposal["target_record_ref"])

      question = Correction.question_for(proposal, record)
      journal(surface, ACCEPTANCE_REQUESTED, Contract.requested_path, binding,
              { "subject_candidate_ref" => proposal["proposal_id"],
                "verification_receipt_ref" => verification_receipt_ref,
                "question" => question })

      { "question" => question,
        "proposal_ref" => proposal["proposal_id"],
        "correction_kind" => proposal["correction_kind"],
        "target_record_ref" => proposal["target_record_ref"],
        "verification_receipt_ref" => verification_receipt_ref,
        "current_content" => record.dig("content", "statement_or_structured_content"),
        "evidence_refs" => proposal["correction_evidence_refs"] }
    end

    # 第三步：使用者明確同意之後，更正才生效。
    #
    # **舊記錄那一列完全不動**（`in_place_record_overwrite` 是 forbidden，
    # 而 store 也用 trigger 擋著）。生效的方式是發一張 supersession receipt，
    # 現況由 `EffectiveState.for_record` 推導。
    def apply_correction!(proposal_ref:, verification_receipt_ref:, consent:,
                          new_record_ref: nil, surface:, binding: nil)
      authorize!(surface, binding)
      rows = read_rows(surface: surface, binding: binding)
      proposal = correction_proposal!(rows, proposal_ref)
      correction_verification!(rows, verification_receipt_ref, proposal)

      # 確認走同一套 `Acceptance`，但 subject 是提案本身。
      problem = Acceptance.problem(consent,
                                   candidate: { "candidate_id" => proposal["proposal_id"] })
      raise Rejected.new(CORRECTION_NOT_ACCEPTED, problem) unless problem.nil?

      acceptance_request!(candidate: { "candidate_id" => proposal["proposal_id"] },
                          verification: { "receipt_id" => verification_receipt_ref },
                          question: consent["question"])

      acceptance = build_correction_acceptance(
        proposal: proposal, consent: consent,
        verification_receipt_ref: verification_receipt_ref, surface: surface, rows: rows
      )

      # 拒絕只留痕，不生效——與升格同一條原則。這條路沒有第二列要落地，
      # 所以不需要跨列的原子性。
      unless Acceptance.accepted?(consent)
        commit_prepared!([prepare_row!(kind: Acceptance::KIND, resource: acceptance,
                                       idempotency_key: "accept:#{acceptance["acceptance_ref"]}")],
                         surface: surface, binding: binding)
        return { acceptance: acceptance, receipt: nil }
      end

      receipt = build_supersession(proposal: proposal, acceptance: acceptance,
                                   verification_receipt_ref: verification_receipt_ref,
                                   new_record_ref: new_record_ref)
      self_check = Correction.receipt_problem(receipt, proposal: proposal)
      raise Rejected.new("PMR_SUPERSESSION_RECEIPT_SELF_INCONSISTENT", self_check) unless self_check.nil?

      # **精確重放要在「target 還有效嗎」之前判。**
      #
      # review 第 3 輪 P1：原本先檢查 target effective，所以**第一次其實成功
      # 的請求，在網路逾時後原封不動重試會收到
      # PMR_CORRECTION_TARGET_NOT_EFFECTIVE** ——它已經不 effective，正是因為
      # 那次請求成功了。既有的 idempotent replay 語意是「逐欄相同的重放是
      # 合法 no-op」，這裡要先認出那個情形。
      #
      # 內容**不同**的第二次更正仍然被擋（下面的 effective 檢查 ＋ store 綁
      # target 的 idempotency key 兩道）。
      # **比對 id 並回傳既存那張**，不是比對整個 receipt。
      #
      # 我第一版比對整個 hash，但 receipt 帶 `chronology.created_at`——
      # 隔一秒重試內容就不同，於是認不出重放，reviewer 報的那個 bug 會回來。
      # 自己用變異測出來的：同秒內測試會綠，隔 1.2 秒就
      # `PMR_CORRECTION_TARGET_NOT_EFFECTIVE`。**與 verification／acceptance
      # 兩種 receipt 被抓過的是同一個坑**（repair-01 的 P1-4a）。
      #
      # 比 id 是安全的：`receipt_id` 是 (proposal, acceptance, new_record_ref)
      # 的內容位址，所以 id 相同代表有意義的欄位都相同，差的只有時刻——
      # 而時刻應該保留第一次的，那才是事實。
      existing = rows.find do |r|
        r[:row_id] == receipt["receipt_id"] && r[:kind] == Correction::RECEIPT_KIND
      end
      unless existing.nil?
        return { acceptance: acceptance, receipt: existing[:resource], replayed: true }
      end

      assert_target_effective!(rows, proposal["target_record_ref"])

      # **acceptance 與 supersession 一起落地或一起不落地。**
      #
      # review 第 3 輪 P1 的第二個反例：原本 acceptance 先自己寫入、再驗
      # supersession 並另開交易——於是 SUPERSEDE 少帶 new_record_ref 時，
      # 系統留下「使用者已接受這次更正」的 receipt，而更正根本沒生效
      # （acceptance 1 → 2、supersession 0）。
      #
      # 升格那條路早就有這個保護（acceptance ＋ links ＋ Record 同一交易），
      # **我做了卻沒套到更正** ——這已經是第三個同形狀的遺漏，所以本輪另立
      # 一支 gate 對照表（test/gate_parity.rb）把升格有的逐條鎖住。
      # **順序與 pending 都重要**：supersession 的 `personal_acceptance_ref`
      # 必須解析得到，而 acceptance 這時還沒落地，所以要把它當成
      # 「即將一起落地的那批」餵進判定——與升格的 Record／links 同一做法。
      prepared = [prepare_row!(kind: Acceptance::KIND, resource: acceptance,
                               idempotency_key: "accept:#{acceptance["acceptance_ref"]}")]
      prepared << prepare_row!(
        kind: Correction::RECEIPT_KIND, resource: receipt,
        idempotency_key: "supersede-target:#{proposal["target_record_ref"]}",
        pending: prepared
      )
      commit_prepared!(prepared, surface: surface, binding: binding)
      { acceptance: acceptance, receipt: receipt }
    end

    # 更正那一側的查核憑證解析。
    #
    # ## 為什麼這支只剩三行
    #
    # review 連**四次**找到「升格有、更正沒有」的 gate：subject 綁定、
    # store 的唯一性、原子落地＋精確重放，然後是這一條——**完整解析**。
    #
    # 前三次我都是「再補一條判斷」，第四次 reviewer 一句話點破為什麼補不完：
    #
    # > 八條清單的固定數量只能證明八條沒少，不能證明 gate inventory 完整
    #
    # 所以根本問題不是清單不夠長，是**我寫了平行實作而不是重用**。只要兩條
    # 路徑各有一份判定，升格那邊加的任何新 gate 就不會自動套到更正。
    #
    # 修法：這支**呼叫 `Verification.receipt_problem`**——與升格的
    # `verification_row!` 同一支 parser。於是 checks 與 status 的一致性、
    # subject 綁定、tenant／owner 綁定、基本形狀，全部一次到位；
    # 以後 parser 加什麼，更正自動跟著有。
    #
    # 實測反例（直接 SQL 插一張持久化的偽造 receipt：subject 對、
    # status=PASS、checks 卻是 FAIL、identity 錯、issued_by=CALLER_FORGED）：
    # 修前 `correction_question` 與 `apply_correction!` 都成功並寫入
    # supersession；修後兩者都在 journal 之前被拒。
    #
    # **產品不得信任持久化的列。** 那一列可能是舊版本或直接存取寫進去的。
    private def correction_verification!(rows, receipt_ref, proposal)
      row = rows.find { |r| r[:row_id] == receipt_ref && r[:kind] == Verification::KIND }
      raise Rejected.new("PMR_VERIFICATION_RECEIPT_UNKNOWN", receipt_ref.to_s) if row.nil?

      # proposal 映成 parser 要的 subject identity 形狀（parser 以
      # `candidate_id` 認 subject，更正的 subject 就是提案本身）。
      subject = { "candidate_id" => proposal["proposal_id"],
                  "tenant_id" => proposal["tenant_id"],
                  "employee_owner_ref" => proposal["employee_owner_ref"] }
      problem = Verification.receipt_problem(row[:resource], candidate: subject)
      raise Rejected.new("PMR_VERIFICATION_RECEIPT_NOT_FOR_SUBJECT", problem) unless problem.nil?

      must_be = Correction.gate.fetch("verification_status_must_be")
      unless row[:resource]["verification_status"] == must_be
        raise Rejected.new("PMR_VERIFICATION_NOT_PASSED",
                           "查核結果是 #{row[:resource]["verification_status"]}，" \
                           "不得請使用者確認更正")
      end

      row[:resource]
    end

    # target 現在還是「有效的記憶」嗎。
    #
    # review NO_GO P1-2：原本只檢查 Record 存在，所以已經作廢的那筆可以被
    # 再更正一次，而且兩張 receipt 同秒時 EffectiveState 與回報值會分裂。
    private def assert_target_effective!(rows, record_ref)
      idx = EffectiveState.index(rows)
      state = EffectiveState.for_record(record_ref, idx)
      return if state["effective"]

      raise Rejected.new(CORRECTION_TARGET_NOT_EFFECTIVE,
                         "那筆記憶現在是 #{state["state"]}（#{state["standing"]}），" \
                         "不能再更正一次；要改就對**現在有效的**那一筆提出更正")
    end

    private def correction_proposal!(rows, ref)
      row = rows.find { |r| r[:row_id] == ref && r[:kind] == Correction::PROPOSAL_KIND }
      raise Rejected.new(CORRECTION_PROPOSAL_UNKNOWN, ref.to_s) if row.nil?

      row[:resource]
    end

    # 更正的確認紀錄：重用 AcceptanceReceipt，subject 是提案。
    #
    # **只建構，不落地** ——落地由呼叫端與 supersession 一起 commit，
    # 否則會留下「已接受但沒生效」的半套狀態。
    private def build_correction_acceptance(proposal:, consent:, verification_receipt_ref:,
                                            surface:, rows:)
      ref = EvidenceSnapshot.acceptance_receipt_ref(
        EvidenceSnapshot.digest_of(JSON.generate(
          [proposal["proposal_id"], verification_receipt_ref,
           consent["decision"], consent["answer"]]
        ))
      )
      prior = rows.find { |r| r[:row_id] == ref && r[:kind] == Acceptance::KIND }
      return prior[:resource] unless prior.nil?

      { "acceptance_ref" => ref,
        "tenant_id" => proposal["tenant_id"],
        "employee_owner_ref" => proposal["employee_owner_ref"],
        "subject_candidate_ref" => proposal["proposal_id"],
        "verification_receipt_ref" => verification_receipt_ref,
        "question" => consent["question"],
        "answer" => consent["answer"],
        "decided_by" => Acceptance::DECIDED_BY,
        "decision" => consent["decision"],
        "issued_by" => SURFACES.fetch(surface, surface.to_s),
        "issued_at" => now }
    end

    private def build_supersession(proposal:, acceptance:, verification_receipt_ref:,
                                   new_record_ref:)
      kind = proposal["correction_kind"]
      receipt = {
        "receipt_id" => EvidenceSnapshot.supersession_receipt_ref(
          EvidenceSnapshot.digest_of(JSON.generate(
            [proposal["proposal_id"], acceptance["acceptance_ref"], new_record_ref]
          ))
        ),
        "tenant_id" => proposal["tenant_id"],
        "employee_owner_ref" => proposal["employee_owner_ref"],
        "origin_proposal_ref" => proposal["proposal_id"],
        "target_record_ref" => proposal["target_record_ref"],
        "correction_kind" => kind,
        # **永遠保有 old_record_ref** ——那是 history_erasure 的反證。
        "old_record_ref" => proposal["target_record_ref"],
        # 狀態由 correction_kind 依契約映射，不收呼叫端的值。
        "resulting_record_status" => Correction.status_for(kind),
        "verification_status" => Correction.gate.fetch("verification_status_must_be"),
        "verification_receipt_ref" => verification_receipt_ref,
        "personal_acceptance_ref" => acceptance["acceptance_ref"],
        "chronology" => { "created_at" => now }
      }
      receipt["new_record_ref"] = new_record_ref if Correction.requires_new_record?(kind)
      receipt
    end

    # --- 召回（SSP-292）--------------------------------------------------

    RECALL_REQUEST_INVALID = "PMR_RECALL_REQUEST_INVALID"

    # 依 intent 把相關的記憶叫出來，回一個 MemoryContextPack。
    #
    # Runtime 這邊**只做三件事**：授權、讀列、把列交給 `Recall`。組 pack 的
    # 邏輯全在那個純函式模組裡，所以它不可能繞過這裡的授權，也能被單獨測。
    #
    # 注意這支**不新增讀取權限**：它走的是既有的 `read_rows`（因此有
    # `STORE_READ` 留痕），然後在那批列上做權限決定與有界選取。它的價值是
    # **收窄**，不是打開——取代「撈全部再讓模型自己挑」那條契約禁止的形狀。
    # `now` 可注入，與 `ReviewQueue.due` ／ `ReviewLedger.build_done` 同一慣例。
    # 「複查期限已過」只有時間會產生，而 store 用 trigger 擋住就地改列
    # （`in_place_record_overwrite`），所以測試無法偽造一筆過期的 Record——
    # 只能把時鐘往前推。產品呼叫端一律不傳，拿到真實時間。
    def recall(request:, surface:, binding: nil, now: Time.now.utc)
      problem = Recall.request_problem(request)
      raise Rejected.new(RECALL_REQUEST_INVALID, problem) unless problem.nil?

      rows = read_rows(surface: surface, binding: binding)
      Recall.build_pack(request: request, rows: rows, now: now,
                        required_fields: Contract.recall_pack_required_fields)
    end

    # --- closeout --------------------------------------------------------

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
        # `CLOSEOUT_REJECTED` **不是 committed write** ——它代表一次被拒的
        # 嘗試，什麼都沒落地。宣稱 committed 等於用既有語彙偽裝它。
        unless [ "STORE_READ", CLOSEOUT_REJECTED, ACCEPTANCE_REQUESTED ].include?(kind)
          op["transaction"] = { "committed" => true }
        end
        payload = payload_json && JSON.parse(payload_json)
        case kind
        when "STORE_WRITE" then op["row"] = payload
        when "CLOSEOUT_COMMIT" then op["closeout"] = payload
        when CLOSEOUT_REJECTED then op["rejection"] = payload
        when ACCEPTANCE_REQUESTED then op["request"] = payload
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
