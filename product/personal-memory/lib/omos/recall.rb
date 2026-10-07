# frozen_string_literal: true

require "digest"
require "time"
require "json"
require "set"
require_relative "effective_state"

module OMOS
  # 召回（SSP-292 `recall_context_pack`）。
  #
  # **為什麼要有這個模組**：MCP 的 `personal_memory_read` 的 input schema 是
  # 空的，它把該身分能看到的**所有列全部回傳**，讓模型自己挑。契約明寫那個
  # 形狀是禁止的：
  #
  #   recall_context_pack.unrestricted_global_personal_memory_search = forbidden
  #   contract.forbidden = [SEARCH_ALL_THEN_PROMPT_GUARD, UNRESTRICTED_GLOBAL_SEARCH,
  #                         STALE_WITHOUT_FRESHNESS, CROSS_OWNER_WITHOUT_INTERSECTION]
  #
  # 今天 store 裡只有幾筆，看不出問題。到幾百筆時它同時是 context budget
  # 災難和契約違反。
  #
  # **順序是契約硬要求的**（`permission_ordering`）：
  #
  #   decision_before_candidate_set: true   權限決定在候選集形成之前
  #   decision_scope_covers_selected: true  決定的範圍要覆蓋每一筆被選中的
  #
  # 所以這裡的流程是：驗請求 → 做權限決定（算出它涵蓋哪些 ref）→ 只在那個
  # 範圍內形成候選 → 依 intent 選 → 出 pack。**不是**先撈全部再過濾。
  #
  # `permission_decision_ref` 是**內容位址**（決定內容的雜湊），不是指向某一
  # 列的指標。理由：pack 是 projection 不是 durable row，所以不另建 resource；
  # 而一個指不到東西的 ref 正是我在升格卡被 review 抓到的 nominal receipt
  # 問題。內容位址可以靠重算驗證，沒有東西需要解析。
  module Recall
    RECORD_KIND = "PersonalMemoryRecord"
    CANDIDATE_KIND = "PersonalMemoryCandidate"
    RECALLABLE_KINDS = [RECORD_KIND, CANDIDATE_KIND].freeze

    # gap notice 的理由——契約的 `gap_notice_reasons`，不是自由文字。
    STALE_PRESENT = "STALE_PRESENT"
    NOT_APPLICABLE_FILTERED = "NOT_APPLICABLE_FILTERED"
    BUDGET_OMITTED = "BUDGET_OMITTED"

    REQUEST_FIELDS = %w[intent requester_identity requester_scope
                        ownership_mode visibility_scope context_budget].freeze

    # review NO_GO P1-4：`context_budget` 原本完全由呼叫端給、沒有上限，
    # 配上「`relevance` 把 memory_kind 也算進文字」，實測
    # `intent=DECISION, context_budget=1_000_000_000` 會回傳全部 DECISION 列
    # ——那正是本卡要消除的 context budget 災難，被模型自己傳的參數重建。
    #
    # 所以上限由**產品**定，不是模型。超過就擋，不是靜默夾到上限：靜默夾會
    # 讓呼叫端以為自己拿到了它要的範圍。
    MAX_CONTEXT_BUDGET = 20_000
    DEFAULT_CONTEXT_BUDGET = 4_000

    # review NO_GO（第 2 輪）P1：`context_budget` 只累計**內容字元數**，
    # 而 pack 還會在六個陣列裡重複展開每一筆的 ref 與 metadata
    # （covered_refs／selected_memories／source_refs／applicability／
    # freshness／permission_intersection_refs）。
    #
    # 實測 600 筆兩字內容：報 `used 7090/20000`，實際 JSON **700 KB**；
    # 5000 筆約 5.3 MB。報表說只用了三分之一，實際已經爆量——
    # 那正是本卡要消除的 context 災難，從 metadata 那一側重建。
    #
    # 所以上限有三道，都由**產品**定：
    #
    #   MAX_PACK_BYTES          完整序列化後的硬上限（真正的保護）
    #   MAX_SELECTED_MEMORIES   筆數上限（metadata 是逐筆長出來的）
    #   MAX_COVERED_REFS_EMITTED  覆蓋清單本身也要有界（5000 個 ref 就 350KB）
    #
    # 超過一律**整筆略過並說明**，不截斷內容——截斷會讓人讀到半句話卻
    # 以為是全部。
    MAX_PACK_BYTES = 64_000
    MAX_SELECTED_MEMORIES = 20
    MAX_COVERED_REFS_EMITTED = 50

    # review NO_GO P1-3：原本 `owned_by?` 只比 owner／tenant，
    # `requester_scope`／`ownership_mode`／`visibility_scope` 三欄只是被雜湊進
    # decision ref、**完全沒有承重**。實測把三欄改成 NO_ACCESS／
    # NOT_THE_ROW_MODE／NO_ACCESS，WAL 記憶照樣被召回。
    #
    # 本輪只支援一種模式，所以做法是**把它鎖死**而不是假裝有完整的
    # permission intersection：不支援的模式一律 fail closed，而支援的那組
    # 必須與列上的 governance 對應。
    SUPPORTED_REQUESTER_SCOPES = %w[EMPLOYEE_PRIVATE SELF_ONLY].freeze

    # 本輪支援的 scope mode。**ownership_mode 與 visibility_scope 不再寫死**，
    # 而是由它經契約推導（`Contract.governance_pair_for`）——修前這裡寫的是
    # `EMPLOYEE_OWNED`／`EMPLOYEE_PRIVATE`，兩個都不在它們各自欄位的宣告詞彙裡。
    SUPPORTED_SCOPE_MODE = "EMPLOYEE_PRIVATE"


    module_function

    # 本輪支援的 ownership／visibility 配對——由 SUPPORTED_SCOPE_MODE 經契約
    # 推導，產品端不寫死（見契約的 row_governance_derivation）。
    def supported_ownership_mode
      Contract.governance_pair_for(SUPPORTED_SCOPE_MODE).fetch("ownership_mode")
    end

    def supported_visibility_scope
      Contract.governance_pair_for(SUPPORTED_SCOPE_MODE).fetch("visibility_scope")
    end

    # 請求的完整性。回 nil 代表完整。
    def request_problem(request)
      return "沒有 request" unless request.is_a?(Hash)

      REQUEST_FIELDS.each do |f|
        return "request 缺 #{f}" if request[f].nil?
      end
      unless request["intent"].is_a?(String) && !request["intent"].strip.empty?
        return "intent 必須是非空字串——沒有 intent 就只能回傳全部，那是契約禁止的形狀"
      end

      budget = request["context_budget"]
      unless budget.is_a?(Integer) && budget.positive?
        return "context_budget 必須是正整數（字元數上限）"
      end
      if budget > MAX_CONTEXT_BUDGET
        return "context_budget=#{budget} 超過產品上限 #{MAX_CONTEXT_BUDGET}；" \
               "上限由產品定，呼叫端不得自行解除（否則召回退化成回傳全部）"
      end

      # 不支援的模式一律 fail closed——**不是**當成「沒有符合的列」靜默回空，
      # 那會讓呼叫端以為自己真的查過了。
      unless SUPPORTED_REQUESTER_SCOPES.include?(request["requester_scope"])
        return "requester_scope=#{request["requester_scope"].inspect} 不受支援；" \
               "本輪只支援 #{SUPPORTED_REQUESTER_SCOPES.join("／")}"
      end
      unless request["ownership_mode"] == supported_ownership_mode
        return "ownership_mode=#{request["ownership_mode"].inspect} 不受支援；" \
               "本輪只支援 #{supported_ownership_mode}"
      end
      unless request["visibility_scope"] == supported_visibility_scope
        return "visibility_scope=#{request["visibility_scope"].inspect} 不受支援；" \
               "本輪只支援 #{supported_visibility_scope}"
      end

      identity = request["requester_identity"]
      return "requester_identity 必須是 map" unless identity.is_a?(Hash)

      %w[employee_owner_ref tenant_id].each do |f|
        return "requester_identity 缺 #{f}" if identity[f].to_s.strip.empty?
      end

      nil
    end

    # **第一步：權限決定。** 在看任何 intent、形成任何候選集之前做完。
    #
    # 回傳 `{ ref:, tuple:, covered_refs: }`。`covered_refs` 就是這個決定
    # 涵蓋的範圍——之後的選取只能在它裡面挑，所以
    # `decision_scope_covers_selected` 是結構性成立的，不是靠事後檢查。
    def permission_decision(request:, rows:)
      identity = request["requester_identity"]
      tuple = { "employee_owner_ref" => identity["employee_owner_ref"],
                "tenant_id" => identity["tenant_id"],
                "ownership_mode" => request["ownership_mode"],
                "visibility_scope" => request["visibility_scope"],
                "requester_scope" => request["requester_scope"] }

      covered = rows.select { |r| RECALLABLE_KINDS.include?(r[:kind]) }
                    .select { |r| owned_by?(r[:resource], tuple) }
                    .map { |r| r[:row_id] }

      { "ref" => "urn:omos:personal-memory:permission-decision:" \
                 "#{Digest::SHA256.hexdigest(JSON.generate([tuple, covered.sort]))[0, 32]}",
        "tuple" => tuple,
        "covered_refs" => covered }
    end

    # 跨 owner 需要 intersection（契約的 `CROSS_OWNER_WITHOUT_INTERSECTION`）。
    # 本輪只做自己的記憶，所以這裡就是「必須完全相同」——**不是**放寬，
    # 是把「本輪不支援跨 owner」寫成程式。
    def owned_by?(resource, tuple)
      return false unless resource.is_a?(Hash)

      # **比 `applicability.scope_mode`，不比 governance 的配對。**
      #
      # 契約的 `row_governance_derivation.legacy_rows_rule`：store 是
      # append-only、`in_place_record_overwrite` 又是 forbidden，所以在推導
      # 規則之前寫入的列**永遠**留著舊值（EMPLOYEE_OWNED／EMPLOYEE_PRIVATE）。
      #
      # 若這裡比配對，那些舊記憶會突然召不回來——使用者真實存過的東西消失，
      # 只因為我改了寫入端。而「讀取端同時接受兩套詞彙」是把漂移永久化。
      #
      # 正解是比**從來沒漂移過的那一個欄位**：`scope_mode` 在舊列與新列都是
      # EMPLOYEE_PRIVATE。
      #
      # 準確地說清楚誰承重（review 2026-10-07 更正過我原本的說法）：
      #
      #   請求宣稱的配對      **仍然承重** — 下面拿它跟 scope_mode 推導出的
      #                       `pair` 比對，不符就不給
      #   列上的配對          **讀取時完全不看** — 一個欄位都沒讀
      #   列上的 scope_mode   讀取時的唯一依據
      #
      # 我原本寫「三欄仍然承重，只是驗在對的地方」——**那是錯的**。列上的
      # ownership／visibility 不只是換地方承重，而是不再承重；它們是
      # scope_mode 的衍生投影（Owner 2026-10-07 裁決），沒有獨立權威。
      pair = Contract.governance_pair_for(resource.dig("applicability", "scope_mode"))
      resource["employee_owner_ref"] == tuple["employee_owner_ref"] &&
        resource["tenant_id"] == tuple["tenant_id"] &&
        !pair.nil? &&
        pair["ownership_mode"] == tuple["ownership_mode"] &&
        pair["visibility_scope"] == tuple["visibility_scope"]
    end

    # intent 的關鍵詞。刻意不做語意比對——本輪要驗的是**形狀**
    # （先權限、有界選取、該有 gap notice 就有），不是檢索品質。
    # 換成向量索引時這支是唯一要改的地方。
    def terms_of(intent)
      intent.to_s.downcase
            .gsub(/[[:punct:]]/, " ")
            .split(/\s+/)
            .reject { |t| t.length < 2 }
            .uniq
    end

    # 一筆列與 intent 的相關度。0 代表不相關（會被算進
    # `not_applicable_filtered_count`）。
    def relevance(resource, terms)
      # review NO_GO P1-4：原本把 `memory_kind` 一起納入比對文字，於是
      # `intent="DECISION"` 會命中每一筆 DECISION 列——與無上限的 budget 合起來
      # 就是「回傳全部」。只比內容。
      text = resource.dig("content", "statement_or_structured_content").to_s.downcase
      return 0 if text.empty?

      # 中文沒有空白分詞，所以兩邊都要做 substring 比對；
      # 英文詞則靠 terms 本身已經切好。
      terms.count { |t| text.include?(t) }
    end

    def stale?(resource, now)
      due = resource.dig("governance", "review_due_at")
      return false if due.nil?

      begin
        Time.parse(due.to_s) < now
      rescue StandardError
        false
      end
    end

    def content_of(resource)
      resource.dig("content", "statement_or_structured_content").to_s
    end

    # 組 pack。**純函式**：rows 由 Runtime 授權後讀出來交進來，
    # 這支不碰 store，所以它不可能繞過授權，也可以被單獨測。
    #
    # `runtime.rb` 已經 919 行（另有重構卡），所以組裝邏輯留在這裡，
    # Runtime 那邊只剩授權、讀列、交給這支。
    def build_pack(request:, rows:, now: Time.now.utc, required_fields:)
      decision = permission_decision(request: request, rows: rows)
      covered = decision["covered_refs"]

      # 候選集**只能**從決定的範圍裡來。
      #
      # 而且要排除「已升格的提案」：它的內容已經以 Record 的身分在裡面了，
      # 再以提案身分出現一次，使用者會看到同一件事兩筆、其中一筆還標著
      # 「尚未驗證」。狀態判斷走 `EffectiveState`，不在這裡自己反查。
      state_index = EffectiveState.index(rows)
      superseded = state_index[:promoted].keys.to_set
      # 已被更正（作廢或被取代）的記憶不再召回。
      #
      # **它們仍在資料庫裡**——`history_erasure` 是 forbidden，所以更正不是
      # 刪除。不召回的理由是「它已經不是現在有效的那一筆」，而不是它不見了。
      # 判斷一律走 EffectiveState，不在這裡自己反查 supersession receipt。
      corrected = state_index[:supersessions].keys.to_set
      in_scope = rows.select { |r| covered.include?(r[:row_id]) }
                     .reject { |r| r[:kind] == CANDIDATE_KIND && superseded.include?(r[:row_id]) }
                     .reject { |r| r[:kind] == RECORD_KIND && corrected.include?(r[:row_id]) }
      terms = terms_of(request["intent"])

      scored = in_scope.map do |r|
        { row: r, score: relevance(r[:resource], terms) }
      end
      not_applicable = scored.count { |x| x[:score].zero? }
      relevant = scored.reject { |x| x[:score].zero? }

      # 排序：相關度優先，然後**已驗收的記憶優先於提案**，再然後新的優先。
      ordered = relevant.sort_by do |x|
        [-x[:score], x[:row][:kind] == RECORD_KIND ? 0 : 1,
         -(created_at_of(x[:row][:resource]).to_i)]
      end

      budget = request["context_budget"]
      used = 0
      selected = []
      # review 第 3 輪 P2：上一版把三種不同的原因都算成
      # 「因為 context budget 沒放進來」，於是筆數上限擋下的資料被講成字元數
      # 不夠。原因要分開數、分開講，否則呼叫端會去調錯的旋鈕。
      omitted = { "context_budget" => 0, "selected_limit" => 0, "pack_bytes" => 0 }

      ordered.each do |x|
        res = x[:row][:resource]
        body = content_of(res)
        if selected.size >= MAX_SELECTED_MEMORIES
          omitted["selected_limit"] += 1
          next
        end
        if used + body.length > budget
          omitted["context_budget"] += 1
          next
        end

        used += body.length
        selected << entry_for(x[:row], res, x[:score], now, state_index)
      end

      request_ref = "urn:omos:personal-memory:recall-request:" \
                    "#{Digest::SHA256.hexdigest(JSON.generate(deep_sorted(request)))[0, 32]}"

      # **序列化之後才知道有沒有超標**，所以組裝 → 量 → 不合就丟一筆再組。
      # 丟的是整筆（從相關度最低的那端），不是截內容。
      pack = nil
      loop do
        pack = assemble_pack(request_ref: request_ref, decision: decision, covered: covered,
                             selected: selected, budget: budget, used: used,
                             omitted: omitted, not_applicable: not_applicable, now: now)
        # **`pack_bytes` 自己也算進大小。**
        #
        # review 第 4 輪 P1：上一版先在 `pack_bytes` 還是 `null` 時量測、
        # 再把數字填進去——填完 JSON 就變大了，卻不再重量。精準構造可得到
        # `reported=64000, actual=64001`，同時破壞兩件事：64000 的硬上限被
        # 超過，而且 `budget_usage.pack_bytes` 不等於實際序列化大小。
        bytes = settle_pack_bytes!(pack)
        break if bytes <= MAX_PACK_BYTES || selected.empty?

        dropped = selected.pop
        used -= content_of_entry(dropped).length
        omitted["pack_bytes"] += 1
      end

      problem = pack_problem(pack, required_fields)
      raise ArgumentError, "pack 自我檢查失敗：#{problem}" unless problem.nil?

      pack
    end

    # 把一組已選中的記憶組成 pack。抽出來是因為序列化超標時要**重組**。
    #
    # `permission_decision_covered_memory_refs` 本身也要有界：5000 個 ref 就
    # 350KB，就算一筆都沒選中也會爆。做法是**先放進每一筆被選中的 ref**
    # （否則 `decision_scope_covers_selected` 這條不變式無法被檢查），再補到
    # 上限，並另外給 `permission_decision_covered_count` 說出真正的總數。
    # 這是刻意的表示法選擇，不是漏掉——截斷時會出 notice。
    def assemble_pack(request_ref:, decision:, covered:, selected:, budget:, used:,
                      omitted:, not_applicable:, now:)
      selected_refs = selected.map { |m| m["memory_ref"] }
      emitted_covered = (selected_refs + (covered - selected_refs)).first(MAX_COVERED_REFS_EMITTED)
      covered_truncated = covered.size > emitted_covered.size

      # review 第 3 輪 P2：**notice 一律依最終的 `selected` 重算。**
      #
      # 上一版 `stale_seen` 是在裁切之前算的，所以位元組上限把 stale 那筆丟掉
      # 之後，pack 仍然宣稱「選中的記憶裡有已過複查期限的」——實測
      # selected_stale=0 卻出 STALE_PRESENT。這支每一輪重組都會被呼叫，
      # 所以在這裡算就自然跟著最終結果。
      notices = []
      if selected.any? { |m| m["stale"] }
        notices << { "reason" => STALE_PRESENT,
                     "detail" => "選中的記憶裡有已過複查期限的，每一筆都帶 freshness 可自行判斷" }
      end
      if not_applicable.positive?
        notices << { "reason" => NOT_APPLICABLE_FILTERED,
                     "detail" => "#{not_applicable} 筆在權限範圍內但與這次的 intent 不相關" }
      end
      # 三種原因分開講——呼叫端才知道該調哪個旋鈕，或者根本調不動
      # （筆數與位元組上限由產品定，呼叫端無法放寬）。
      if omitted["context_budget"].positive?
        notices << { "reason" => BUDGET_OMITTED,
                     "detail" => "#{omitted["context_budget"]} 筆超出你給的 context_budget" \
                                 "（#{budget} 字元）沒放進來，不是不存在" }
      end
      if omitted["selected_limit"].positive?
        notices << { "reason" => BUDGET_OMITTED,
                     "detail" => "#{omitted["selected_limit"]} 筆超出單次筆數上限 " \
                                 "#{MAX_SELECTED_MEMORIES}（產品定，無法放寬）沒放進來" }
      end
      if omitted["pack_bytes"].positive?
        notices << { "reason" => BUDGET_OMITTED,
                     "detail" => "#{omitted["pack_bytes"]} 筆因為整包超過 " \
                                 "#{MAX_PACK_BYTES} bytes 被裁掉（產品定，無法放寬）" }
      end
      # 零結果也要有 gap notice（卡片 A6）。靜默的空結果與「真的查過但沒有」
      # 分不出來——那正是 gap notice 存在的理由。放在這裡是因為只有組裝時
      # 才知道最終 selected 是不是空的。
      if selected.empty? && notices.empty?
        notices << { "reason" => NOT_APPLICABLE_FILTERED,
                     "detail" => covered.empty? ? "這個範圍內還沒有任何記憶可以召回" :
                                 "權限範圍內有 #{covered.size} 筆，但沒有一筆與這次的 intent 相關" }
      end
      if covered_truncated
        notices << { "reason" => BUDGET_OMITTED,
                     "detail" => "權限範圍共 #{covered.size} 筆，覆蓋清單只列出 " \
                                 "#{emitted_covered.size} 筆（上限 #{MAX_COVERED_REFS_EMITTED}，" \
                                 "含全部被選中的）" }
      end

      { "pack_id" => "urn:omos:personal-memory:context-pack:" \
                     "#{Digest::SHA256.hexdigest(JSON.generate([request_ref, selected_refs]))[0, 32]}",
        "request_ref" => request_ref,
        "permission_decision_ref" => decision["ref"],
        # 這不是宣稱，是順序的結果：covered_refs 在 intent 被看之前就算完了。
        "permission_decision_before_selection" => true,
        "permission_decision_covered_memory_refs" => emitted_covered,
        "permission_decision_covered_count" => covered.size,
        "permission_decision_covered_truncated" => covered_truncated,
        # review 第 3 輪 Q2：`permission_decision_ref` 是**完整** covered 集合
        # 的雜湊，所以覆蓋清單被截斷之後**無法只從 pack 重算它**。
        # 舊的「內容位址可重算驗證」那句宣稱因此不成立，這裡把實際情況寫明：
        # 要重算需要完整的 covered 集合（未截斷時 pack 裡就有，截斷時沒有）。
        "permission_decision_ref_recomputable_from_pack" => !covered_truncated,
        "selected_memories" => selected,
        "source_refs" => selected.flat_map { |m| m["source_refs"] }.uniq,
        "applicability" => selected.map { |m| { "memory_ref" => m["memory_ref"],
                                                "scope_mode" => m["scope_mode"] } },
        "freshness" => selected.map { |m| { "memory_ref" => m["memory_ref"],
                                            "freshness" => m["freshness"],
                                            "stale" => m["stale"] } },
        "permission_intersection_refs" => selected.map { |m|
          { "memory_ref" => m["memory_ref"], "intersection_ref" => decision["ref"] } },
        "not_applicable_filtered_count" => not_applicable,
        "omitted_or_gap_notice" => notices,
        # **四道上限與各自的實際筆數都報出來。** 上一版只報了兩道，
        # 卻在交付包裡寫「三道都報出來」——那是過度宣稱。
        "budget_usage" => { "limit" => budget, "used" => used,
                            "selected_count" => selected.size,
                            "selected_limit" => MAX_SELECTED_MEMORIES,
                            "pack_byte_limit" => MAX_PACK_BYTES,
                            "covered_ref_limit" => MAX_COVERED_REFS_EMITTED,
                            # pack_bytes 由呼叫端在量完之後填回（組裝時還不知道）。
                            "pack_bytes" => nil,
                            "omitted_by_reason" => omitted.dup,
                            "omitted_for_budget" => omitted.values.sum } }
    end

    # 把 `pack_bytes` 算到固定點，回傳**與最終 JSON 完全相同**的大小。
    #
    # 為什麼會有固定點：填進去的數字位數只會離散地變動，所以一兩輪之後
    # 「寫進去的值」與「寫進去之後的實際大小」就一致了。跨位數邊界
    # （例如 9999 → 10000）也只會多一個字元，下一輪就穩定。
    #
    # 加迴圈上限是因為「無法收斂」必須 fail loud——靜默回一個不準的數字，
    # 正是這一輪被退的原因。
    def settle_pack_bytes!(pack)
      previous = nil
      8.times do
        bytes = JSON.generate(pack).bytesize
        return bytes if bytes == previous

        pack["budget_usage"]["pack_bytes"] = bytes
        previous = bytes
      end
      raise "pack_bytes 無法收斂到固定點——不得回報一個與實際不符的大小"
    end

    def content_of_entry(entry)
      entry.is_a?(Hash) ? entry["content"].to_s : ""
    end

    # 一筆被選中的記憶。**提案與已驗收的記憶必須分得出來**——
    # 本輪之前 Record 不可能存在，現在會，所以混在一起是真的風險。
    #
    # review NO_GO P1-2：上一版只用投影來「排除已升格的」，剩下的 Candidate
    # 一律印 PROPOSED 文案 ＋ 列上建立當時的 governance。實測 receipt 已 PASS
    # 的 candidate，召回仍回 standing="提案，尚未驗證也未經你同意"、
    # verification_status="NOT_RUN"——VERIFIED／VERIFICATION_FAILED／DECLINED
    # 三態全部說錯。投影算出來的狀態必須真的進到輸出。
    def entry_for(row, res, score, now, state_index)
      record = row[:kind] == RECORD_KIND
      g = res["governance"] || {}
      state = if record
                { "state" => EffectiveState::PROMOTED,
                  "standing" => EffectiveState.standing_of(EffectiveState::PROMOTED),
                  "verification_status" => g["verification_status"],
                  "verification_receipt_ref" => g["verification_receipt_ref"],
                  "acceptance_decision" => g["acceptance_status"],
                  "personal_acceptance_ref" => g["personal_acceptance_ref"] }
              else
                EffectiveState.for_candidate(row[:row_id], state_index)
              end
      verified_at = state_index[:verifications][row[:row_id]]&.fetch("issued_at", nil)
      # 被取代的那一筆雖然不會被選中，但 pack 的消費端可能拿著舊 ref 來問，
      # 所以 entry 一律帶現況；對 Record 就是 EffectiveState 的那一組。
      record_state = record ? EffectiveState.for_record(row[:row_id], state_index) : nil

      { "memory_ref" => row[:row_id],
        "kind" => row[:kind],
        "effective_state" => state["state"],
        # 一句給人看的話，不是欄位代號；文案只有 EffectiveState 一個來源。
        "standing" => state["standing"],
        "memory_kind" => res["memory_kind"],
        "content" => content_of(res),
        # **來自憑證，不是列上建立當時的值。** Candidate 列的 governance 永遠
        # 是 NOT_RUN／PENDING，直接印它等於謊報。
        "verification_status" => state["verification_status"] || g["verification_status"],
        "acceptance_status" => state["acceptance_decision"] || g["acceptance_status"],
        "verification_receipt_ref" => state["verification_receipt_ref"],
        "personal_acceptance_ref" => state["personal_acceptance_ref"],
        # 被取代時指向接替它的那一筆；沒有更正時是 nil。
        "replaced_by" => record_state && record_state["replaced_by"],
        "record_state" => record_state && record_state["state"],
        "scope_mode" => res.dig("applicability", "scope_mode"),
        "source_refs" => Array(res.dig("applicability", "applies_to_refs")),
        # freshness 一律要有值，否則契約的 STALE_WITHOUT_FRESHNESS 成立。
        #
        # 優先序：列上的 governance.freshness（Record 有）→ 這一筆最後一張
        # 查核憑證的 issued_at（查核過的 Candidate 有）→ 建立時刻。
        # basis 一律標明依據，不讓人誤判來源。
        "freshness" => g["freshness"] || verified_at ||
                       res.dig("chronology", "created_at").to_s,
        "freshness_basis" => (g["freshness"] || verified_at) ? "LAST_VERIFIED" : "CREATED_AT",
        "stale" => stale?(res, now),
        "relevance" => score }
    end

    def created_at_of(res)
      Time.parse(res.dig("chronology", "created_at").to_s)
    rescue StandardError
      Time.at(0).utc
    end

    def deep_sorted(obj)
      case obj
      when Hash then obj.keys.sort.each_with_object({}) { |k, acc| acc[k] = deep_sorted(obj[k]) }
      when Array then obj.map { |v| deep_sorted(v) }
      else obj
      end
    end

    # pack 的 13 個必填欄位齊不齊、而且內容自我一致。回 nil 代表沒問題。
    def pack_problem(pack, required_fields)
      return "pack 不是 map" unless pack.is_a?(Hash)

      required_fields.each do |f|
        return "pack 缺 #{f}" if pack[f].nil?
      end

      unless pack["permission_decision_before_selection"] == true
        return "permission_decision_before_selection 必須為 true" \
               "（契約的 decision_before_candidate_set）"
      end

      selected = pack["selected_memories"]
      return "selected_memories 必須是陣列" unless selected.is_a?(Array)

      covered = pack["permission_decision_covered_memory_refs"]
      return "permission_decision_covered_memory_refs 必須是陣列" unless covered.is_a?(Array)

      # **decision_scope_covers_selected**：被選中的每一筆都必須在決定的
      # 範圍內。這條是契約的核心，所以發出去之前自己先驗一次。
      outside = selected.map { |m| m["memory_ref"] } - covered
      unless outside.empty?
        return "有被選中的記憶不在權限決定的範圍內：#{outside.first(2).inspect}"
      end

      # intersection 要逐筆對齊，否則「跨 owner 必須有 intersection」無從檢查。
      inter = pack["permission_intersection_refs"]
      return "permission_intersection_refs 必須是陣列" unless inter.is_a?(Array)

      missing = selected.map { |m| m["memory_ref"] } - inter.map { |e| e["memory_ref"] }
      return "有被選中的記憶沒有 intersection 條目：#{missing.first(2).inspect}" unless missing.empty?

      # STALE_WITHOUT_FRESHNESS：任何一筆都要帶 freshness，否則「新舊」
      # 這件事無從判斷，而契約把那列為 forbidden。
      stale_no_freshness = selected.select { |m| m["freshness"].to_s.strip.empty? }
      unless stale_no_freshness.empty?
        return "有被選中的記憶沒有 freshness（契約禁止 STALE_WITHOUT_FRESHNESS）"
      end

      notices = pack["omitted_or_gap_notice"]
      return "omitted_or_gap_notice 必須是陣列" unless notices.is_a?(Array)

      bad = notices.reject { |n| [STALE_PRESENT, NOT_APPLICABLE_FILTERED, BUDGET_OMITTED].include?(n["reason"]) }
      return "gap notice 的 reason 不在契約列舉內：#{bad.first&.fetch("reason", nil).inspect}" unless bad.empty?

      nil
    end
  end
end
