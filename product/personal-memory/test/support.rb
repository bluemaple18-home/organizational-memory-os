# frozen_string_literal: true
#
# conformance 共用支援：檢查收集、測試資料、真的 MCP stdio 用戶端、假 HOME。
#
# 三支 conformance 原本各自重寫了 check/RESULTS、link_body、EMP 與一份幾乎
# 相同的 stdio 用戶端。那正是自己一路在 review 裡被罰的「第二份實作」，
# 只是發生在測試側，所以集中到這裡。

require "json"
require "digest"
require "open3"
require "fileutils"

# conformance 一律不得碰到真的 launchd／真人 session。
#
# 這一行不只是宣告：OMOS::Schedule.launchctl 看到它就會當場 raise，
# 所以任何忘了注入替身的測試會**立刻轉紅**，而不是安靜地在執行者的
# gui/<uid> 裡 bootstrap 一個指向 tmpdir 的 job（2026-10-01 review 實際抓到）。
#
# 子行程也吃得到——測試若透過 exe/ 入口跑完整流程，這個變數會被繼承。
ENV["OMOS_CONFORMANCE"] = "1"

module Support
  # **執行期的表面紀錄。**
  #
  # review NO_GO（第 2 輪）P2：`surface_coverage.rb` 第一版是掃測試原始碼的
  # 正規式，所以**一行註解** `# client.call_tool("personal_memory_recall")`
  # 就算覆蓋——它只能叫 source inventory，不能宣稱「真的被呼叫過」。
  # 我立那支斷言正是為了防「宣稱的事沒被證明」，結果它自己就犯了同一條。
  #
  # 改法：真的被呼叫時**在執行期寫一筆**，斷言去讀那份紀錄。註解寫不出紀錄。
  def self.record_surface(kind, name)
    path = ENV["OMOS_SURFACE_LOG"]
    return if path.nil? || path.empty?

    File.open(path, "a") { |f| f.puts("#{kind}\t#{name}") }
  rescue StandardError
    # 紀錄失敗不得影響被測行為。
    nil
  end

  # --- 假時間 ---------------------------------------------------------
  #
  # 契約驗收 12 要求收斂的時間邊界要有 deterministic 測試，而且**不得真的
  # sleep 5 秒**。所以 Schedule 的 clock／sleeper 一律注入：clock 讀假的
  # monotonic 值，sleeper 不睡、只把它往前推。
  #
  # 共用一個累加的讀數是安全的：converge_to 每次呼叫都自己記 started，
  # 只看差值，所以單調遞增就夠。
  FAKE_NOW = { t: 0.0 }
  TSEAM = { clock: -> { FAKE_NOW[:t] }, sleeper: ->(d) { FAKE_NOW[:t] += d } }.freeze

  # --- 檢查收集與輸出 --------------------------------------------------

  class Checks
    attr_accessor :group

    def initialize(label)
      @label = label
      @rows = []
      @group = nil
    end

    def check(name, detail, ok, group: @group)
      @rows << [ok ? "PASS" : "FAIL", group, name, detail.to_s]
      ok
    end

    # 這台機器上**無法驗證**的命題。
    #
    # 只有兩種合法用法，且都必須說清楚由誰負責：workspace B 沒有 repo
    # 原件可比對（由 repo 側的 drift gate 負責），以及需要真 Host 才能觀測
    # 的項目。一律印成 N/A 而不是 PASS——把驗不到的東西報成通過，正是
    # 本產品一路在防的「假成功」。N/A 不影響離開碼，但會出現在報表上。
    def skip(name, reason, group: @group)
      @rows << ["N/A", group, name, reason.to_s]
      nil
    end

    # 期待被治理層拒絕，且**實際資料表不得多出任何一列**。
    def expect_rejected(name, code, store, group: @group)
      before = store.db.get_first_value("SELECT COUNT(*) FROM memory_rows")
      actual = begin
        yield
        nil
      rescue OMOS::Runtime::Rejected => e
        e.code
      end
      after = store.db.get_first_value("SELECT COUNT(*) FROM memory_rows")
      check(name, actual.nil? ? "未被拒絕（預期 #{code}）" : actual.to_s,
            actual == code && before == after, group: group)
    end

    # **check ID manifest：把「總檢查數」從列印值變成強制的不變量。**
    #
    # 2026-10-01 review P1-2：`總檢查 485` 只是 puts 出來的數字。模擬非 Darwin
    # 時整個 quarantine 群組被 `next` 跳過，測試仍以 `478/478｜總檢查 478`
    # exit 0——沒有任何東西會因此轉紅。
    #
    # 現在：每一輪把實際的 check 名稱集合與 manifest 比對。
    #   · ID 重複          → FAIL
    #   · 少了 manifest 裡的 → FAIL（環境分支必須登記 N/A，不能直接跳過）
    #   · 多了 manifest 沒有的 → FAIL（新增檢查要刻意更新 manifest）
    # 環境差異只允許出現在 PASS／N/A 之間，不允許出現在「有沒有這一列」。
    def manifest_path
      File.join(__dir__, "manifest", "#{@label.split.first}.txt")
    end

    def manifest_problem
      names = @rows.map { |_, _, n, _| n }
      dup = names.tally.select { |_, c| c > 1 }.keys
      return "check ID 重複：#{dup.first(3).inspect}" unless dup.empty?
      # **manifest 缺失必須 fail closed。**
      #
      # 原本寫 `return nil unless File.file?(…)`——把「沒有 manifest」當成
      # 「沒有問題」。移走 3a.txt 之後整套不變量就失效了，而且 exit 0
      # （2026-10-01 review P1 以隔離變異證實）。
      #
      # 要建立新 manifest 只有一條路：明確帶 OMOS_DUMP_MANIFEST=1。
      unless File.file?(manifest_path)
        return "manifest 不存在：#{manifest_path}" \
               "（要建立請明確執行 OMOS_DUMP_MANIFEST=1）"
      end

      expected = File.readlines(manifest_path, chomp: true).reject(&:empty?)
      missing = expected - names
      extra = names - expected
      return nil if missing.empty? && extra.empty?

      parts = []
      parts << "少了 #{missing.size} 項（環境分支必須登記 N/A，不得直接跳過）：#{missing.first(3).inspect}" unless missing.empty?
      parts << "多了 #{extra.size} 項（新增檢查要更新 manifest）：#{extra.first(3).inspect}" unless extra.empty?
      parts.join("；")
    end

    def report!
      width = @rows.map { |_, _, n, _| n.length }.max || 20
      groups = @rows.map { |r| r[1] }.compact.uniq
      ordered = groups.empty? ? @rows : groups.flat_map { |g| @rows.select { |r| r[1] == g } }
      ordered.each do |st, g, n, d|
        prefix = g ? "#{st} #{g}" : st
        puts format("%-6s %-#{width}s  %s", prefix, n, d)
      end
      # 產生／更新 manifest 是**刻意**的動作，要明確帶環境變數。
      # 這樣「新增檢查」不會自動被接受，一定要有人決定更新 manifest。
      # 必須**恰等於** "1"。原本只判非 nil，於是 OMOS_DUMP_MANIFEST=0 或空字串
      # 也會覆寫 manifest，與交付包宣稱的「明確帶 =1」不一致（review P2）。
      if ENV["OMOS_DUMP_MANIFEST"] == "1"
        FileUtils.mkdir_p(File.dirname(manifest_path))
        File.write(manifest_path, @rows.map { |_, _, n, _| n }.join("\n") + "\n")
        puts "manifest 已寫入 #{manifest_path}（#{@rows.size} 項）"
      end

      problem = manifest_problem
      unless problem.nil?
        @rows << ["FAIL", nil, "check manifest 不符", problem]
        # 錯因也印到 stderr。只放在失敗摘要裡的話，實際差了哪幾項要自己去翻
        # 報表比對——review 指出那是診斷品質問題。
        warn "\n[manifest] #{problem}"
      end
      failed = @rows.count { |st, _, _, _| st == "FAIL" }
      skipped = @rows.count { |st, _, _, _| st == "N/A" }
      # **總檢查數要印出來。**
      #
      # `x/y PASS` 的分母排除了 N/A，所以在不同環境會跳動——有 codex 的機器
      # 跑 485/485，沒有的跑 483/483，看起來像 regression。跨環境不變的是
      # **總檢查數**（PASS + FAIL + N/A），交付證據要報那個。
      # 2026-10-01 的 A1/A2 review 就是因為少了這一項而被判「證據不可重現」。
      suffix = skipped.zero? ? "" : "（#{skipped} 項本環境無法驗證，見上方 N/A）"
      puts "\n#{@label}：#{@rows.size - failed - skipped}/#{@rows.size - skipped} PASS" \
           "｜總檢查 #{@rows.size}#{suffix}"
      exit(failed.zero? ? 0 : 1)
    end
  end

  # --- 測試資料：依上游 required_fields 組出真的合法的本體 ---------------

  module Fixtures
    EMP = "urn:omos:employee:emp-001"
    # tenant 原本在兩個 body 裡各寫死一次；R3 要拿它當 tuple 的另一半，
    # 所以抽成單一來源。
    TENANT = "t-acme"
    CAND = "urn:omos:personal-memory:candidate:01900000-0000-7000-8000-0000000000c9"

    module_function

    def link_id(suffix) = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000#{suffix}"
    def record_id(suffix) = "urn:omos:personal-memory:record:01900000-0000-7000-8000-0000000000#{suffix}"

    def link_body(link_id, target)
      { "link_id" => link_id, "tenant_id" => TENANT, "employee_owner_ref" => EMP,
        "target_ref" => target, "evidence_ref" => "urn:omos:evidence:ev-001",
        "source_anchor_ref" => "urn:omos:source-anchor:sa-001",
        "source_anchor_profile" => "MARKDOWN_TEXT_V1", "relation" => "SUPPORTS",
        "anchor_resolution" => "EXACT_MATCH",
        "provenance" => { "created_by" => EMP, "created_at" => "2026-09-20T09:00:00Z" } }
    end

    # **沒有「預設就能成功建立 Record」的共享 fixture。**
    #
    # 2026-10-01 review P1-2：原本的 `record_body` 把兩個 receipt ref 寫死成
    # `vr-001` / `pa-001`，那兩個字串全 repo 只存在於這裡——改成任意不存在的
    # 字串，Record 照樣落地、3a 照樣全綠。那是「A2 未完成」的證據。
    #
    # 合法的 receipt issuance（A5／A6）尚未實作，所以現在**不提供任何
    # 預設值**：呼叫端必須明確傳入它要測的 receipt ref，並自己說明那是
    # 合法的還是偽造的。等 A3 落地後，偽造的會被解析擋下。
    FORGED_VERIFICATION_RECEIPT = "urn:omos:verification-receipt:FORGED-not-issued"
    FORGED_ACCEPTANCE_RECEIPT = "urn:omos:personal-acceptance:FORGED-not-issued"

    def record_body(record_id, link_ref, verification_receipt:, acceptance_receipt:)
      { "record_id" => record_id, "tenant_id" => TENANT, "employee_owner_ref" => EMP,
        "origin_candidate_ref" => CAND, "memory_kind" => "DECISION",
        "content" => { "statement_or_structured_content" => "改用 WAL 模式以支援並行讀取" },
        "applicability" => { "scope_mode" => "EMPLOYEE_PRIVATE",
                             "applies_to_refs" => ["urn:omos:project:omos"] },
        "validity_interval" => { "effective_from" => "2026-09-01T00:00:00Z" },
        "support_link_refs" => [link_ref],
        "candidate_snapshot" => { "candidate_status" => "ACCEPTED_FOR_RECORD",
                                  "verification_status" => "PASS", "acceptance_status" => "ACCEPTED" },
        # governance 的配對由 scope_mode 依契約推導（row_governance_derivation），
        # 所以 fixture 也用正規那組，不用修前的 EMPLOYEE_OWNED／EMPLOYEE_PRIVATE。
        "governance" => { "ownership_mode" => "EMPLOYEE_CONTROLLED", "visibility_scope" => "SELF_ONLY",
                          "verification_status" => "PASS", "acceptance_status" => "ACCEPTED",
                          "verification_receipt_ref" => verification_receipt,
                          "personal_acceptance_ref" => acceptance_receipt,
                          "sensitivity" => "NORMAL", "acl_ref" => "urn:omos:acl:acl-001",
                          "freshness" => "CURRENT", "review_due_at" => "2026-12-01T00:00:00Z",
                          "conflict_refs" => [], "supersedes" => [], "superseded_by" => [],
                          "retention_state" => "RETAINED" },
        "chronology" => { "created_at" => "2026-09-20T09:00:00Z",
                          "effective_from" => "2026-09-01T00:00:00Z" },
        "record_status" => "ACTIVE" }
    end

    def closeout(period, item, status, attempt, promotion_key: "pk-001")
      { "review_period_id" => period, "scheduled_review_period_start" => "2026-09-18",
        "scheduled_anchor_at" => "2026-09-18T15:00:00Z", "actual_closeout_at" => "2026-09-18T17:30:00Z",
        "attempt_kind" => attempt, "final_status" => status, "catch_up_deadline_passed" => true,
        "selected_item_refs" => [item],
        "item_dispositions" => { item => { "category" => "MATERIALLY_CHANGED",
                                           "promotion_ref" => "urn:omos:promotion:pr-001",
                                           "promotion_idempotency_key" => promotion_key } },
        # **完整的 interview**：這個 fixture 代表「一次正常、已確認的關帳」。
        # G1 之後，沒有完整 interview 的關帳不算把週期關掉（Owner 裁決 J2），
        # 所以驗 terminal 唯一性之類的測試必須用已確認的關帳當基準。
        # 「沒有／不完整 interview」的案例在 conformance_3a 的 I2／I3 單獨驗。
        # `decided_by` 的 key 必須與 `selected_item_refs` 完全對齊
        # （L4：逐筆可見）。這裡 selected 是 `[item]`，所以 decided_by 恰好
        # 一筆。
        "interview" => { "questions" => ["這週有哪些是真的決定了的？"],
                         "answers" => ["WAL 那件事週三定了"],
                         "decided_by" => { item => "USER" } } }
    end
  end

  # --- 真的 MCP stdio 子進程（一個實例＝一個進程）-----------------------

  # 真的跑 SessionStart hook executable，餵真 Host 的 stdin 形狀。
  # 測試不自己捏造 binding——binding 只能由 hook 落地、由 server 讀回。
  HOOK_EXE = File.expand_path("../exe/omos-personal-memory-session-start", __dir__)

  module_function

  # `home:` 一定要能注入。hook 會用 `File.expand_path("~/.omos/…")` 讀
  # install receipt 與 store——那是 **process 級別**的路徑，`--home` 之類的
  # 參數攔不住它。不傳 HOME 的話測試會去讀執行者真實的家目錄。
  # `home:` 是**必填**，不給預設值。
  #
  # hook 會用 `File.expand_path("~/.omos/…")` 讀 install receipt 與 store，
  # 那是 **process 級別**的路徑，`--home` 之類的參數攔不住。實際發生過：
  # 這支原本沒有 home 參數，於是測試把執行者真實家目錄的 `~/.omos` 建了出來
  # （45 KB 空 store ＋ 25 筆 journal）。設成必填，忘了傳會在呼叫當下就炸，
  # 不會安靜地跑到別人的家目錄去。
  def run_session_start(host:, session_id:, cwd:, state_dir:, home:,
                        scope_mode: "EMPLOYEE_PRIVATE", source: "startup")
    payload = JSON.generate({ "session_id" => session_id, "cwd" => cwd,
                              "hook_event_name" => "SessionStart", "source" => source })
    env = { "OMOS_SESSION_STATE_DIR" => state_dir, "HOME" => home }
    out, err, st = Open3.capture3(env,
                                  HOOK_EXE, "--host", host, "--runtime-scope-mode", scope_mode,
                                  stdin_data: payload)
    [out, err, st]
  end

  class MCPClient
    EXE = File.expand_path("../exe/omos-personal-memory-mcp", __dir__)

    # `home:` 是**必填**，理由與 `run_session_start` 相同：server 會用
    # `File.expand_path("~/.omos/…")` 讀 install receipt 取 personal_identity
    # （bounded projection 卡 R4），那是 **process 級別**的路徑，
    # `OMOS_PERSONAL_MEMORY_STORE` 之類的環境變數攔不住。
    #
    # 實際發生過：ReadTool 開始需要 identity 之後，這支還沒有 home 參數，
    # 於是 spawn 出來的 server 會去讀**執行者真實家目錄**的 receipt——
    # 在有正式安裝的機器上，conformance 會讀到真人的身分。設成必填，
    # 忘了傳會在呼叫當下就炸。
    # `exe:` 可指定從**哪個 artifact** 起 server。預設是 repo 內的 exe。
    #
    # 需要它的理由：關帳要過在場確認，而 subprocess 沒辦法 in-process 注入
    # double。Owner 明訂要用「測試 artifact 的協定相容 helper」，所以那幾條
    # 測試會先安裝一份 artifact、把 stub 放進去、再從那份 artifact 起 server。
    # **不得**把 stub 放進 repo 內的 `vendor/presence/`——那會換掉正式 helper。
    def initialize(store, home:, exe: EXE, host: nil, cwd: nil, state_dir: nil,
                   session_id: nil, scope_mode: "EMPLOYEE_PRIVATE", handshake: true)
      env = { "OMOS_PERSONAL_MEMORY_STORE" => store, "HOME" => home }
      # installer 會把這兩個寫進 MCP 註冊的 env 表；測試照做。
      env["OMOS_HOST"] = host if host
      env["OMOS_RUNTIME_SCOPE_MODE"] = scope_mode if host
      env["OMOS_SESSION_STATE_DIR"] = state_dir if state_dir
      # repair-02：server 自己找 native session id 的來源。目前唯一有官方管道
      # 的是 Claude Code（PROCESS_ENV），測試比照真 Host 把它放進子行程環境。
      env["CLAUDE_CODE_SESSION_ID"] = session_id if session_id && host == "Claude Code"
      @host = host
      opts = cwd ? { chdir: cwd } : {}
      @in, @out, @err, @wait = Open3.popen3(env, exe, **opts)
      @id = 0
      initialize! if handshake
    end

    def initialize!
      rpc("initialize", { "protocolVersion" => "2024-11-05", "capabilities" => {},
                          "clientInfo" => { "name" => @host || "conformance", "version" => "0" } })
      notify("notifications/initialized")
    end

    def rpc(method, params = nil)
      @id += 1
      payload = { "jsonrpc" => "2.0", "id" => @id, "method" => method }
      payload["params"] = params if params
      @in.puts(JSON.generate(payload))
      @in.flush
      line = @out.gets
      line && JSON.parse(line)
    end

    def notify(method, params = {})
      @in.puts(JSON.generate({ "jsonrpc" => "2.0", "method" => method, "params" => params }))
      @in.flush
    end

    # 回傳 [原始 response, 解析後的 tool 內容]
    def call_tool(name, args, meta: nil)
      Support.record_surface("mcp_tool", name)
      params = { "name" => name, "arguments" => args }
      params["_meta"] = meta unless meta.nil?
      res = rpc("tools/call", params)
      text = res&.dig("result", "content", 0, "text")
      [res, text && (begin
        JSON.parse(text)
      rescue JSON::ParserError
        text
      end)]
    end

    def write(kind, resource, key, supersedes = nil)
      args = { "kind" => kind, "resource" => resource, "idempotency_key" => key }
      args["supersedes_ref"] = supersedes if supersedes
      call_tool("personal_memory_write", args).last
    end

    def read = call_tool("personal_memory_read", {}).last
    def closeout(payload) = call_tool("personal_memory_closeout", { "closeout" => payload }).last

    def close
      @in.close
      @wait.value
    rescue IOError
      nil
    end
  end

  # --- 假 HOME：全程不碰使用者的正式設定 --------------------------------

  # repo 原件的所在。workspace B（無 source checkout）沒有這個目錄，此時
  # 「package 與原件位元組相同」在本機無從驗證——由 repo 側的
  # validate_packaged_governance_drift.rb 負責，**不得**改成與自己比對。
  def repo_originals
    root = OMOS::Contract::REPO_ROOT
    Dir.exist?(File.join(root, "規格/v0.1")) ? root : nil
  end

  # 協定相容的測試 stub。
  #
  # Owner 明訂：四條走 subprocess MCP 關帳的驗收**不得永久轉 N/A**，要用
  # 測試 artifact 的協定相容 helper 恢復自動 PASS。
  #
  # subprocess 沒辦法 in-process 注入 double，所以改成**替換測試 artifact 裡的
  # helper**。這不是降級繞過：方向是反的——conformance 下 `Presence` 要求
  # helper 自稱 `TEST_STUB`，忘了放 stub 會當場拒絕，而不是跳出 Touch ID。
  # 正式包的 helper 自稱 `PRODUCTION`，拿正式包跑 conformance 一定被擋。
  module PresenceStub
    STUB = <<~SH
      #!/bin/sh
      # 協定相容的測試 stub。退出碼與正式 helper 相同，但**不跳任何提示**。
      case "$1" in
        --identify) echo TEST_STUB; exit 0 ;;
        --check)    echo PRESENCE_CAPABLE; exit 0 ;;
        --confirm)  [ -n "$2" ] || { echo "usage" >&2; exit 12; }
                    echo PRESENCE_CONFIRMED; exit 0 ;;
        *)          echo "usage" >&2; exit 12 ;;
      esac
    SH

    module_function

    # 把 stub 裝進某個 artifact root，連 checksum 一起更新——
    # `Presence.helper_problem` 會驗 checksum，所以不更新就會被擋。
    def install!(artifact_root)
      dir = File.join(artifact_root, "vendor/presence")
      FileUtils.mkdir_p(dir)
      helper = File.join(dir, "omos-presence-confirm")
      File.write(helper, STUB)
      File.chmod(0o755, helper)
      File.write(File.join(dir, "omos-presence-confirm.sha256"),
                 "#{Digest::SHA256.file(helper).hexdigest}\n")
      helper
    end
  end

  # 測試用的在場確認 double。
  #
  # **注入一律在測試原始碼裡看得見**（驗收 C6 有斷言確認產品碼不注入）。
  # conformance 下真的 `Presence` 會直接 raise，所以忘了注入不會變成
  # 「安靜地跳過 gate」，而是當場失敗。
  class PresenceDouble
    attr_reader :calls, :reasons

    def initialize(outcome: :confirm)
      @outcome = outcome
      @calls = 0
      @reasons = []
    end

    # 注入 double 的測試就是要驗 gate 本身，所以這裡回 true。
    # **產品的預設是關閉**（Owner 裁決：正常回顧不依賴指紋），
    # 關閉時的行為另有檢查。
    def enabled?(*) = true

    def confirm!(reason:, now: Time.now.utc)
      @calls += 1
      @reasons << reason
      return now.utc.iso8601 if @outcome == :confirm

      raise OMOS::Runtime::Rejected.new("PMR_PRESENCE_NOT_CONFIRMED", "double：使用者取消")
    end
  end

  module FakeHome
    module_function

    # 讓沙箱 HOME 長得像一個真的裝好的環境。ReadTool 要 install receipt 的
    # personal_identity 才會回內容，所以沒有這個的沙箱會全部拒絕。
    def seed_install_receipt(home, owner: Fixtures::EMP, tenant: Fixtures::TENANT)
      dir = File.join(home, ".omos/personal-memory")
      FileUtils.mkdir_p(dir)
      identity = owner.nil? && tenant.nil? ? nil : { "employee_owner_ref" => owner,
                                                     "tenant_id" => tenant }.compact
      File.write(File.join(dir, "install-receipt.json"),
                 "#{JSON.pretty_generate({ "personal_identity" => identity })}\n")
      home
    end

    # **不在這裡種 install receipt。** 有測試刻意要「沒有任何身分來源」
    # （3c 的 INBOX_OWNER_IDENTITY_REQUIRED、沒有 receipt 就 rollback），
    # 種進 seed 會把它們弄綠。需要的呼叫端自己叫 seed_install_receipt。
    def seed(home)
      FileUtils.mkdir_p(File.join(home, ".codex"))
      FileUtils.mkdir_p(File.join(home, ".claude"))
      File.write(File.join(home, ".codex/config.toml"),
                 "# 使用者自己的註解\nmodel = \"gpt-5\"\n\n[mcp_servers.foreign]\ncommand = \"f\"\n")
      File.write(File.join(home, ".claude.json"),
                 "#{JSON.pretty_generate({ 'mcpServers' => { 'relay' => { 'command' => 'r' } },
                                           'userState' => { 'k' => 1 } })}\n")
      File.write(File.join(home, ".claude/settings.json"),
                 "#{JSON.pretty_generate({ 'theme' => 'dark' })}\n")
      home
    end

    def read_all(home)
      { codex: File.read(File.join(home, ".codex/config.toml")),
        claude: File.read(File.join(home, ".claude.json")),
        settings: File.read(File.join(home, ".claude/settings.json")) }
    end
  end
end
