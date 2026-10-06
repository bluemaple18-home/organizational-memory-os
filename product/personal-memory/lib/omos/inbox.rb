# frozen_string_literal: true
#
# Personal Inbox / manual capture。
#
# 契約早就宣告了 manual_capture，缺的只是使用面：`write` 只收**已經組好的**
# resource JSON，一般人手上有的是一個 .md 檔。這一層把「一個檔案」翻譯成既有
# 的治理物件鏈，**不新增任何一種資源型別**：
#
#   FILE → managed evidence snapshot → MemorySupportLink → PersonalMemoryCandidate(PROPOSED)
#
# 三件刻意不做的事：
#
#   1. 不直接建 PersonalMemoryRecord。Candidate 是提案，要變成 Record 需要
#      獨立的 record_id、verification receipt 與 personal acceptance——那是人
#      在週五 review 時做的決定，不是匯入的副作用。
#   2. 不旁路 resource evaluator。support link 與 candidate 都走
#      Runtime#write_row，因此與 CLI／MCP 走同一套治理與交易層。
#   3. 缺欄位時不用猜的補。memory_kind 決定這筆記憶的語意，猜錯會讓一筆
#      本來該被 review 的東西安靜地分類錯，所以缺它就回 NEEDS_CANDIDATE_INPUT，
#      snapshot 留著、Candidate 不生成。

require "time"
require_relative "contract"
require_relative "effective_state"
require_relative "evidence_snapshot"
require_relative "capture_source"
require_relative "runtime"

module OMOS
  module Inbox
    # 身分缺失與「內容有問題」是兩種失敗：前者是呼叫端沒給夠，後者是檔案
    # 本身不合格。分開才能給出對的修法提示。
    class IdentityRequired < StandardError; end
    class IdentityIncomplete < StandardError; end

    # resolved identity tuple 的形狀驗證。
    #
    # review P2 裁決：receipt lookup 留在 CLI（explicit > receipt > env），
    # 但**驗證下沉到這裡**——未來 MCP 或其他 caller 直接呼叫 Inbox.import
    # 時，不會各寫一套，也不會完全不驗。
    #
    # 驗到什麼程度，以**契約實際宣告的**為準，不自行發明：
    #
    #   employee_owner_ref  common-vocabulary 的 identifiers.omos_generated
    #                       宣告 ref_template "urn:omos:{resource-kind}:{uuid}"，
    #                       所以至少必須是 urn:omos: 開頭、有 kind 與 id 兩段
    #                       的 ref。**不**強制 UUIDv7——既有資料與 fixture 用
    #                       的是 urn:omos:employee:emp-001，強制會把既有安裝
    #                       打掛，而那不是本次 repair 的授權範圍。
    #   tenant_id           契約**沒有**宣告任何 shape（只有
    #                       tenant_id_required: true）。因此這裡只驗「非空、
    #                       不含空白與控制字元」，**不自行發明 tenant regex**。
    #                       真正的 tenant 形狀該由契約決定，見 repair-01 回報。
    # review P1-1：後半原本是 [^\s:][^\s]* ——只禁了**第一個**字元是冒號，
    # 於是 urn:omos:employee:alpha:extra 照樣通過，不符合這條修法自己宣告的
    # urn:omos:<kind>:<id> 形狀。id 整段都不得含冒號。
    # 仍**不**擴張成 UUIDv7：契約沒有為 employee ref 宣告那個強度。
    # 本輪只支援這一個 scope mode。governance 的配對由它推導，見
    # `Contract.governance_pair_for` 與契約的 `row_governance_derivation`。
    SCOPE_MODE = "EMPLOYEE_PRIVATE"

    OWNER_REF = %r{\Aurn:omos:[a-z0-9][a-z0-9-]*:[^\s:]+\z}
    TENANT_ID = /\A[^\s[:cntrl:]]+\z/

    # Candidate 的 content 只放**來源的可讀摘錄**，不放模型摘要——契約明寫
    # model_summary_as_support: forbidden。這裡取原文前若干字元，並在截斷時
    # 說清楚它被截斷了，免得看的人以為那就是全文。
    EXCERPT_LIMIT = 800

    module_function

    # durable／transient kind 都直接讀契約，不在產品端保留第二份清單。
    # 這也讓安裝 artifact 依既有 Contract 路徑使用自己隨附的治理版本。
    def memory_kinds = Contract.spec.fetch("memory_kinds_phase_1")
    def refused_kinds = Contract.spec.fetch("not_long_lived_memory_by_default")

    def validate_identity!(owner_ref, tenant_id)
      unless owner_ref.is_a?(String) && OWNER_REF.match?(owner_ref)
        raise EvidenceSnapshot::Rejected.new(
          "INBOX_OWNER_REF_MALFORMED",
          "#{owner_ref.inspect}；須為 urn:omos:<kind>:<id> 形式（契約 ref_template）"
        )
      end
      return if tenant_id.is_a?(String) && TENANT_ID.match?(tenant_id)

      raise EvidenceSnapshot::Rejected.new("INBOX_TENANT_ID_MALFORMED", tenant_id.inspect)
    end

    # CLI 入口（薄殼）。真正的流程在 `import_source`，**兩條路共用**。
    def import(runtime, store_path, source_path, memory_kind: nil, owner_ref:, tenant_id:,
               surface: Runtime::SURFACES[:cli], binding: nil, now: Time.now.utc)
      import_source(runtime, store_path, CaptureSource::Build.from_path(source_path),
                    memory_kind: memory_kind, owner_ref: owner_ref, tenant_id: tenant_id,
                    surface: surface, binding: binding, now: now)
    end

    # 共用核心。檔案與文字只差在 `source` 怎麼建（切分文件 §4.6）。
    #
    # **授權在 capture 之前。** 原本的順序是驗身分 → capture（落磁碟）→
    # write_row（第一次 authorize!），也就是授權發生在內容已經被快照之後。
    # MCP capture 不能那樣——會變成「先存下來再問准不准」。
    def import_source(runtime, store_path, source, memory_kind: nil, owner_ref:, tenant_id:,
                      surface: Runtime::SURFACES[:cli], binding: nil, now: Time.now.utc)
      runtime.authorize_capture!(surface: surface, binding: binding)
      # 身分與 kind 的檢查都在 capture **之前**：打錯字或夾帶一個預設不長存的 kind，
      # 都不該讓內容先被收進來。缺 kind（還沒決定）與 kind 錯誤（決定錯了）
      # 是兩回事——前者保留 snapshot 等使用者補，後者連收都不收。
      validate_identity!(owner_ref, tenant_id)

      kind = memory_kind.nil? ? nil : memory_kind.to_s.strip.upcase
      unless kind.nil? || kind.empty?
        if refused_kinds.include?(kind)
          raise EvidenceSnapshot::Rejected.new("INBOX_MEMORY_KIND_NOT_LONG_LIVED", kind)
        end
        unless memory_kinds.include?(kind)
          raise EvidenceSnapshot::Rejected.new("INBOX_MEMORY_KIND_UNKNOWN",
                                               "#{kind}；可用：#{memory_kinds.join(", ")}")
        end
      end

      envelope, snapshot_replayed =
        EvidenceSnapshot.capture(store_path, source, owner_ref: owner_ref,
                                 capture_surface: surface,
                                                         tenant_id: tenant_id, now: now)
      digest = envelope.fetch("content_sha256")

      if kind.nil? || kind.empty?
        return { status: "NEEDS_CANDIDATE_INPUT", evidence_ref: envelope["evidence_ref"],
                 content_sha256: digest, snapshot_replayed: snapshot_replayed,
                 detail: "缺 memory_kind；evidence snapshot 已保留，補上 --memory-kind 後重跑即可" }
      end

      link_id = EvidenceSnapshot.link_ref(digest)
      candidate_id = EvidenceSnapshot.candidate_ref(digest)

      # 先寫 support link，再寫 candidate。順序是被契約決定的：candidate 的
      # support_link_refs 必須解析到 store 裡**已經存在**、且 target_ref 指回
      # 自己的 link，反過來寫會被 evaluator 當場擋下。
      link = runtime.write_row(kind: "MemorySupportLink",
                               resource: link_body(link_id, candidate_id, envelope),
                               idempotency_key: "inbox-link-#{digest}", surface: surface,
                               binding: binding)
      cand = runtime.write_row(kind: "PersonalMemoryCandidate",
                               resource: candidate_body(candidate_id, link_id, envelope,
                                                        kind, store_path),
                               idempotency_key: "inbox-candidate-#{digest}", surface: surface,
                               binding: binding)

      { status: "CANDIDATE_PROPOSED", candidate_id: candidate_id, link_id: link_id,
        evidence_ref: envelope["evidence_ref"], content_sha256: digest,
        snapshot_replayed: snapshot_replayed,
        replayed: link[:replayed] && cand[:replayed] }
    end

    def link_body(link_id, target_ref, envelope)
      { "link_id" => link_id,
        "tenant_id" => envelope.fetch("tenant_id"),
        "employee_owner_ref" => envelope.fetch("employee_owner_ref"),
        "target_ref" => target_ref,
        "evidence_ref" => envelope.fetch("evidence_ref"),
        "source_anchor_ref" => envelope.fetch("source_anchor_ref"),
        "source_anchor_profile" => envelope.fetch("source_anchor_profile"),
        "relation" => "SUPPORTS",
        "anchor_resolution" => "EXACT_MATCH",
        "provenance" => { "created_by" => envelope.fetch("employee_owner_ref"),
                          "created_at" => envelope.fetch("captured_at") } }
    end

    # review P1-2：chronology.created_at 原本吃呼叫端當下的 now，於是同一份
    # 內容隔幾秒再匯入就算出不同的 canonical，撞上 PMR_IN_PLACE_ROW_OVERWRITE。
    # 原本的「連跑 3 次」全落在同一秒，所以假綠。
    #
    # 正確的時間是**第一次 capture 的時間**，它存在 envelope 裡而且重放時
    # 直接沿用——與 id 一樣，同樣的輸入本來就該算出同樣的東西。
    def candidate_body(candidate_id, link_id, envelope, memory_kind, store_path)
      { "candidate_id" => candidate_id,
        "tenant_id" => envelope.fetch("tenant_id"),
        "employee_owner_ref" => envelope.fetch("employee_owner_ref"),
        "memory_kind" => memory_kind,
        "content" => { "statement_or_structured_content" => excerpt(store_path, envelope) },
        "applicability" => { "scope_mode" => SCOPE_MODE,
                             "applies_to_refs" => [envelope.fetch("evidence_ref")] },
        "validity_interval" => { "effective_from" => envelope.fetch("captured_at") },
        "support_link_refs" => [link_id],
        "provenance" => { "generated_from_refs" => [envelope.fetch("evidence_ref")],
                          "proposed_by" => envelope.fetch("employee_owner_ref") },
        # 匯入**不做** verification、也**不做** acceptance：兩者都停在「還沒跑」
        # 的狀態。把它們填成 PASS/ACCEPTED 就是把提案偽裝成已驗收的記憶。
        # ownership_mode 與 visibility_scope **從 scope_mode 依契約推導**，
        # 不寫死（`row_governance_derivation`）。修前這裡寫 EMPLOYEE_OWNED／
        # EMPLOYEE_PRIVATE，兩個都不是它們各自欄位該有的值。
        "governance" => Contract.governance_pair_for(SCOPE_MODE).merge(
          "sensitivity" => "NORMAL",
          "acl_ref" => "urn:omos:acl:employee-private",
          "verification_status" => "NOT_RUN",
          "acceptance_status" => "PENDING"
        ),
        "chronology" => { "created_at" => envelope.fetch("captured_at") },
        "candidate_status" => "PROPOSED" }
    end

    def excerpt(store_path, envelope)
      path = File.join(EvidenceSnapshot.dir_for(store_path, envelope.fetch("content_sha256")),
                       EvidenceSnapshot::BYTES)
      text = File.binread(path).force_encoding(Encoding::UTF_8).strip
      return text if text.length <= EXCERPT_LIMIT

      "#{text[0, EXCERPT_LIMIT]}…（節錄自 #{envelope.dig("origin", "original_filename")}；" \
        "全文見 evidence snapshot #{envelope.fetch("content_sha256")[0, 12]}）"
    end

    # inbox list 的資料一律由既有事實重算：snapshot 目錄 ＋ store 裡的 row。
    # 不新增 inbox table——多一張表就多一份會漂移的狀態。
    def entries(runtime, store_path, surface: Runtime::SURFACES[:cli])
      rows = runtime.read_rows(surface: surface)
      candidates = rows.select { |r| r[:kind] == "PersonalMemoryCandidate" }
                       .to_h { |r| [r[:row_id], r[:resource]] }
      # 建一次索引，逐筆 O(1) 查現況。
      state_index = EffectiveState.index(rows)

      EvidenceSnapshot.list(store_path).map do |env|
        digest = env.fetch("content_sha256")
        cid = EvidenceSnapshot.candidate_ref(digest)
        cand = candidates[cid]
        { "content_sha256" => digest,
          "original_filename" => env.dig("origin", "original_filename"),
          "captured_at" => env["captured_at"],
          "evidence_verifiable" => EvidenceSnapshot.verifiable?(store_path, digest),
          "candidate_id" => cand ? cid : nil,
          "memory_kind" => cand && cand["memory_kind"],
          # `candidate_status` 是**建立當時**的值，append-only 下它永遠是
          # PROPOSED。要顯示現況必須走 `EffectiveState`（reviewer 的 P2：
          # 升格之後 inbox list 仍把那筆顯示成 PROPOSED）。
          #
          # 兩個欄位都留著：`candidate_status` 是列上的事實，
          # `effective_state`／`standing` 是依憑證推導的現況。
          "candidate_status" => cand ? cand["candidate_status"] : "NEEDS_CANDIDATE_INPUT",
          "effective_state" => cand ? EffectiveState.for_candidate(cid, state_index)["state"]
                                    : "NEEDS_CANDIDATE_INPUT",
          "standing" => cand ? EffectiveState.for_candidate(cid, state_index)["standing"]
                             : "還沒指定記憶類型，尚未成為提案" }
      end
    end
  end
end
