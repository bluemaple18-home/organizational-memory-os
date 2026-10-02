# frozen_string_literal: true
#
# omos-personal-memory doctor。
#
# 主卡要求的 13 項，每一項都對**實物**：讀實際設定檔、實際啟動目標、實際開啟
# store。三種結果必須分得開（這是驗收組 B 的核心）：
#
#   CONFIG_PRESENT   設定檔裡有這筆註冊
#   PROCESS_OK       那個 executable 真的能被啟動並完成 MCP 握手
#   STORE_OK         store 真的能開、版本安全、schema 是 migration 鏈的尾巴
#
# 「設定存在」不蘊含「程序能啟動」，後者也不蘊含「store 能用」。任何一項都
# 不接受 caller 自報——doctor 自己去看。

require "json"
require "open3"
require "timeout"
require_relative "contract"
require_relative "host_config"
require_relative "installer"
require_relative "store"
require_relative "session_start"
require_relative "version_guard"

require "shellwords"

module OMOS
  class Doctor
    Result = Struct.new(:id, :status, :detail, keyword_init: true) do
      def ok? = status == "OK"
      def to_h = { "check" => id, "status" => status, "detail" => detail }
    end

    HANDSHAKE_TIMEOUT = 15

    def initialize(home: Dir.home, product_root: File.expand_path("../..", __dir__),
                   store_path: nil, cwd: Dir.pwd)
      @installer = Installer.new(home: home, product_root: product_root, store_path: store_path)
      @product_root = product_root
      @home = home
      @cwd = cwd
    end

    def run
      checks = []
      checks.concat(env_checks)
      checks.concat(store_checks)
      checks.concat(process_checks)
      # repair-03 P2：只有**已交付**的 Host 才檢查安裝狀態。blocked host 依
      # Owner 裁決本來就不該被安裝，把它的「沒裝」報成 FAIL 是誤報——使用者
      # 會以為機器壞了。改成照實說明它為什麼不在交付範圍內。
      Contract.supported_hosts.each { |host| checks.concat(host_checks(host)) }
      checks.concat(blocked_host_checks)
      checks.concat(binding_checks)
      checks.concat(cycle_checks)
      checks.concat(presence_checks)
      checks << uninstall_metadata_check
      checks
    end

    # WARN 是誠實的第三種狀態：「這一項在這台機器上無法觀測」。
    # 它不該被當成健康，也不該被當成失敗——healthy? 以「沒有 FAIL」為準，
    # WARN 由呼叫端另外列出。
    def failures(results = run) = results.select { |r| r.status == "FAIL" }
    def healthy?(results = run) = failures(results).empty?

    private

    def ok(id, detail) = Result.new(id: id, status: "OK", detail: detail)
    def bad(id, detail) = Result.new(id: id, status: "FAIL", detail: detail)
    def warn_(id, detail) = Result.new(id: id, status: "WARN", detail: detail)

    def store_path = @installer.store_path

    # --- 環境：鎖定的直譯器與相依是否到位 ---------------------------------
    #
    # 這兩項原本住在獨立的 preflight.rb。3a 的預檢任務已完成（結果記在卡片），
    # 其餘 10 項都已被 doctor 與 conformance 覆蓋，只剩 gem 版本沒人看，
    # 所以併進來、把那支腳本刪掉，不留一份會漂移的重複檢查。
    # 關帳在場確認的前置檢查（Owner：啟用前驗證目標機器的 CPU／macOS 相容性，
    # 不加入降級繞過）。
    #
    # 用 helper 的 `--check` 模式，**不會跳任何提示**。
    #
    # `capable?` 回 false 分兩種：helper 本身有問題（FAIL——交付包壞了），
    # 或這台機器不能做生物辨識（FAIL——關帳會被拒，使用者需要知道，
    # 不是 WARN）。兩種都讓關帳無法完成，所以都報 FAIL。
    def presence_checks
      root = @product_root
      helper = Presence.helper_path_in(root)
      problem = Presence.problem_for(helper: helper,
                                     checksum: Presence.checksum_path_in(root))
      return [bad("presence_helper", problem)] unless problem.nil?

      archs = `lipo -archs #{helper.shellescape} 2>/dev/null`.split
      identity = Presence.identify(root: root)
      detail = "#{identity}／#{archs.empty? ? "script" : archs.join("+")}"
      # 測試 artifact 裡是協定相容的 stub，那是**刻意的**；交付檢查另有一條
      # 要求正式包自稱 PRODUCTION（conformance_3a）。這裡只要求它說得出自己
      # 是什麼——說不出來就是壞的。
      if identity.nil?
        return [bad("presence_helper", "helper 說不出自己是什麼（--identify 失敗）")]
      end

      # **關閉時不得報 FAIL。**
      #
      # 這條 gate 預設關閉（Owner 裁決：正常回顧不依賴指紋），所以能力不足
      # 不影響任何功能，報 FAIL 會讓 setup exit 1、讓使用者以為機器壞了。
      # 開啟時才是真的阻斷，那時報 FAIL。
      # 讀**這個 doctor 被告知的 home** 的 receipt，不是 process HOME。
      unless Presence.enabled?(@installer.receipt_path)
        return [ok("presence_helper", detail),
                ok("presence_capability", "關帳在場確認未啟用（預設），關帳不需要指紋")]
      end

      if Presence.capable?(root: root)
        [ok("presence_helper", detail),
         ok("presence_capability", "已啟用；這台機器可以做生物辨識，關帳會跳一次確認")]
      else
        [ok("presence_helper", detail),
         bad("presence_capability",
             "已啟用但這台機器無法做生物辨識（Touch ID 未註冊或被停用）；" \
             "關帳會被拒。請啟用 Touch ID 或關閉 " \
             "#{Presence::RECEIPT_FLAG}")]
      end
    end

    def env_checks
      # 判準是 ABI 相容，不是版本字串相等——與 VersionGuard／pinned-ruby.sh
      # 同一個來源。修正前這裡是字串相等，Homebrew 把 ruby@3.4 升到 3.4.11
      # 之後 doctor 會憑空多報一個 FAIL。
      results = [VersionGuard.compatible? ?
                 ok("ruby_version", "#{RUBY_VERSION}（ABI #{VersionGuard.current_abi}）") :
                 bad("ruby_version",
                     "#{RUBY_VERSION}（ABI #{VersionGuard.current_abi}；" \
                     "本 artifact 需要 ABI #{VersionGuard::REQUIRED_ABI || "?"}）")]
      results << begin
        require "sqlite3"
        require "mcp"
        ok("gems_loadable", "sqlite3 #{SQLite3::VERSION} / mcp #{MCP::VERSION}")
      rescue LoadError => e
        bad("gems_loadable", e.message[0, 80])
      end
      results
    end

    # --- STORE_OK 群 -----------------------------------------------------

    def store_checks
      return [bad("store_exists", "store 不存在：#{store_path}"),
              bad("store_writable", "無 store"),
              bad("sqlite_version_safe", "無 store"),
              bad("schema_version", "無 store"),
              bad("migration_state", "無 store")] unless File.exist?(store_path)

      store = Store.open(store_path)
      results = [ok("store_exists", store_path)]
      results << (File.writable?(store_path) ? ok("store_writable", "可寫") : bad("store_writable", "不可寫"))
      version = store.sqlite_version
      results << if store.version_at_least?(version, Store::WAL_RESET_FIX)
                   ok("sqlite_version_safe", "#{version}（產品連線回報，≥ #{Store::WAL_RESET_FIX}）")
                 else
                   bad("sqlite_version_safe",
                       "#{version} 低於 WAL-reset 修復版本 #{Store::WAL_RESET_FIX}，多連線寫入可能損毀資料庫")
                 end
      results << (store.journal_mode.to_s.casecmp("wal").zero? ?
                  ok("journal_mode_wal", store.journal_mode) : bad("journal_mode_wal", store.journal_mode))
      receipts = store.migration_receipts
      tail = receipts.last&.dig("to_version")
      results << if !receipts.empty? && store.schema_version == tail
                   ok("schema_version", "#{store.schema_version}（= migration 鏈尾）")
                 else
                   bad("schema_version", "schema_version=#{store.schema_version.inspect} 鏈尾=#{tail.inspect}")
                 end
      results << (receipts.empty? ? bad("migration_state", "無 migration receipt") :
                  ok("migration_state", "#{receipts.size} 筆 receipt"))
      store.close
      results
    rescue Store::VersionUnsafe => e
      [bad("sqlite_version_safe", e.message)]
    end

    # --- PROCESS_OK 群：真的把 executable 叫起來 -------------------------

    # 「程序叫得起來」必須是與「設定存在」「store 可用」**獨立**的結果，
    # 因此未安裝時也要能驗——這時固定 launcher 還不存在（它是安裝產物），
    # 改探產品原始目錄裡的 exe。已安裝時則探 launcher，因為那才是 Host
    # 實際會叫的東西。
    def probe_mcp_command
      launcher = @installer.mcp_command
      return launcher if File.executable?(launcher)

      File.join(@product_root, "exe/omos-personal-memory-mcp")
    end

    def process_checks
      cmd = probe_mcp_command
      return [bad("mcp_executable", "不存在或不可執行：#{cmd}")] unless File.executable?(cmd)

      [ok("mcp_executable", cmd), mcp_handshake_check(cmd)]
    end

    # 「設定裡有」不等於「叫得起來」——這裡真的 spawn 並完成 MCP 握手。
    def mcp_handshake_check(cmd)
      request = JSON.generate({ "jsonrpc" => "2.0", "id" => 1, "method" => "initialize",
                                "params" => { "protocolVersion" => "2024-11-05", "capabilities" => {},
                                              "clientInfo" => { "name" => "doctor", "version" => "0" } } })
      out = nil
      Timeout.timeout(HANDSHAKE_TIMEOUT) do
        out, = Open3.capture3({ "OMOS_PERSONAL_MEMORY_STORE" => store_path }, cmd,
                              stdin_data: "#{request}\n")
      end
      name = JSON.parse(out.lines.first.to_s).dig("result", "serverInfo", "name")
      name == "omos-personal-memory" ? ok("mcp_handshake", "啟動並完成握手") :
        bad("mcp_handshake", "回應非預期：#{out.lines.first.to_s[0, 80]}")
    rescue Timeout::Error
      bad("mcp_handshake", "#{HANDSHAKE_TIMEOUT} 秒內未完成握手")
    rescue StandardError => e
      bad("mcp_handshake", "#{e.class}: #{e.message[0, 80]}")
    end

    # --- CONFIG_PRESENT 群：逐 Host 讀實際設定 ---------------------------

    # blocked host：不檢查安裝狀態，只照實回報「這一版沒交付它、為什麼、
    # 什麼條件下會解除」。這是已知狀態，不是故障。
    def blocked_host_checks
      blocked = Contract.runtime.fetch("blocked_hosts_v1", {})
      blocked.map do |host, entry|
        warn_("#{tag(host)}_not_delivered",
              "#{entry["reason"]}：本版不交付此 Host，依裁決不安裝。解除條件：#{entry["unblock_condition"].to_s.strip}")
      end
    end

    def host_checks(host)
      config = HostConfig.new(host, home: @home, command_map: @installer.command_map)
      present = config.present?
      return [bad("#{tag(host)}_config_file", "設定檔不存在：#{config.mcp_config_path}")] unless present[:mcp_config]

      snapshot = config.snapshot
      profile = Contract.spec.dig("personal_memory_host_binding_v1", "host_profiles", host)
      results = [ok("#{tag(host)}_config_file", config.mcp_config_path)]

      mcp_present = snapshot["mcp_entries"].key?(config.own_mcp_id)
      results << (mcp_present ? ok("#{tag(host)}_mcp_visible", config.own_mcp_id) :
                  bad("#{tag(host)}_mcp_visible", "設定檔內找不到 #{config.own_mcp_id}"))

      # repair-01：形狀已對齊 Host 官方 schema——event → matcher group →
      # handler[]，handler 帶 type/command 且無 id（依據 codex-cli 0.153.2
      # binary 內的 HookHandlerConfig / MatcherGroup，以及 Claude Code 官方
      # hook 文件）。MCP 註冊那一側已由真的 codex CLI 解析確認。
      # 仍為 WARN 的原因只剩一個：**尚未由真 Host 實際觸發過這個 hook**，
      # 因此「寫得對」與「真的會被叫起來」還差一次真人實測。
      hook = snapshot["session_start_hooks"].find { |h| h["id"] == config.own_hook_id }
      results << if hook.nil?
                   bad("#{tag(host)}_session_start_hook_present", "SessionStart command hook 未寫入")
                 else
                   warn_("#{tag(host)}_session_start_hook_present",
                         "command hook 已寫入；Host 是否已觸發由 runtime/trust 檢查另行判定")
                 end

      if host == "Codex"
        results << codex_cli_identity_check
        bind_tool = Contract.spec.dig("personal_memory_host_binding_v1", "bootstrap_contract",
                                      "native_session_id_source", "Codex", "bind_tool_name")
        bind_present = config.session_start_mcp_tool_present?(server: config.own_mcp_id, tool: bind_tool)
        results << (bind_present ?
                    ok("codex_session_bind_hook_present", "#{config.own_mcp_id}/#{bind_tool}") :
                    bad("codex_session_bind_hook_present", "SessionStart mcp_tool identity bridge 未寫入"))
        results << codex_hook_trust_check(config, profile) if bind_present
        results << codex_context_injection_check
      end

      # 漂移判定委派切片 2 既有 evaluator（含 command_ref 對不上的情況）
      drift = config.own_registration_problem
      results << (drift.nil? ? ok("#{tag(host)}_registration_intact", "未漂移") :
                  bad("#{tag(host)}_registration_intact", drift))

      # 遮蔽：同名設定被更高優先序蓋掉
      results << shadow_check(host, profile, config)
      results
    rescue HostConfig::DiscoveryError => e
      [bad("#{tag(host)}_config_file", e.message[0, 120])]
    end

    def codex_cli_identity_check
      codex = ENV["OMOS_CODEX_BIN"] || executable_on_path("codex")
      return warn_("codex_cli_identity", "找不到 codex CLI；無法記錄 binary/version") if codex.nil?

      out, err, status = Open3.capture3(codex, "--version")
      version = (out.lines + err.lines).map(&:strip).find { |line| line.start_with?("codex-cli ") }
      return warn_("codex_cli_identity", "#{codex} 無法取得版本") unless status.success? && version

      resolved = begin
        File.realpath(codex)
      rescue StandardError
        codex
      end
      detail = resolved == codex ? "#{codex} | #{version}" : "#{codex} -> #{resolved} | #{version}"
      ok("codex_cli_identity", detail)
    rescue StandardError => e
      warn_("codex_cli_identity", "版本觀測失敗：#{e.class}: #{e.message.to_s[0, 80]}")
    end

    # 每週回顧的 AI 訪問靠 SessionStart 的 `hookSpecificOutput.additionalContext`
    # 把「本週還沒回顧」送到模型眼前（CARD-WEEKLY-REVIEW-INTERVIEW-20261001）。
    #
    # Codex 支援這個欄位是**實測過的**：binary 有 `additionalContextLimit`
    # 這個 hook 設定欄位，0.153.2 與 0.158.0 都有。但 binary 裡同時有
    # 「this event cannot emit additionalContext」這條錯誤路徑，代表有事件
    # 白名單，而**靜態字串看不出 SessionStart 在不在裡面**。
    #
    # 產品也沒有辦法從外面觀測「模型到底有沒有收到那段 context」。
    # 所以照實回報 WARN——不得因為「欄位存在」就宣稱注入成功
    # （驗收 6：不支援時不得顯示健康）。
    def codex_context_injection_check
      warn_("codex_context_injection",
            "Codex 消費 additionalContext 已實測（hook 設定有 additionalContextLimit），" \
            "但 SessionStart 是否在可 emit 的事件白名單內無法從外部觀測；" \
            "若回顧提示沒出現在 Codex，請改用「做這週的回顧」主動開口")
    end

    def codex_hook_trust_check(config, profile)
      codex = ENV["OMOS_CODEX_BIN"] || executable_on_path("codex")
      return warn_("codex_session_hook_trust", "找不到 codex CLI，無法觀測 hook trust") if codex.nil?

      payload = codex_hooks_list(codex)
      hooks = Array(payload.dig("result", "data")).flat_map { |entry| Array(entry["hooks"]) }
      source = File.expand_path(config.hook_config_path)
      command_ref = profile.dig("session_start_registration", "command_ref")
      expected_command = @installer.command_map.find do |cmd, ref|
        ref == command_ref && cmd.include?("--host")
      end&.first
      bind_tool = Contract.spec.dig("personal_memory_host_binding_v1", "bootstrap_contract",
                                    "native_session_id_source", "Codex", "bind_tool_name")

      command_hook = hooks.find do |hook|
        hook["handlerType"] == "command" && File.expand_path(hook["sourcePath"].to_s) == source &&
          hook["command"] == expected_command
      end
      bind_hook = hooks.find do |hook|
        hook["handlerType"] == "mcpTool" && File.expand_path(hook["sourcePath"].to_s) == source &&
          hook["server"] == config.own_mcp_id && hook["tool"] == bind_tool
      end
      return warn_("codex_session_hook_trust", "Codex hooks/list 看不到本產品兩個 SessionStart handler") if command_hook.nil? || bind_hook.nil?

      statuses = { "command" => command_hook["trustStatus"], "mcp_tool" => bind_hook["trustStatus"] }
      return ok("codex_session_hook_trust", "command + mcp_tool 均 trusted") if statuses.values.all? { |v| v == "trusted" }

      warn_("codex_session_hook_trust", "尚未 trusted：#{statuses.map { |k, v| "#{k}=#{v || "unknown"}" }.join(", ")}")
    rescue Timeout::Error
      warn_("codex_session_hook_trust", "codex hooks/list 逾時，trust 狀態無法觀測")
    rescue StandardError => e
      warn_("codex_session_hook_trust", "trust 狀態無法觀測：#{e.class}: #{e.message.to_s[0, 80]}")
    end

    def executable_on_path(name)
      ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).each do |dir|
        path = File.join(dir, name)
        return path if File.file?(path) && File.executable?(path)
      end
      nil
    end

    def codex_hooks_list(codex)
      env = { "HOME" => @home, "CODEX_HOME" => File.join(@home, ".codex") }
      Timeout.timeout(5) do
        Open3.popen3(env, codex, "app-server", "--stdio") do |stdin, stdout, _stderr, wait_thr|
          write_rpc(stdin, 1, "initialize",
                    { "clientInfo" => { "name" => "omos-doctor", "version" => "1" },
                      "capabilities" => { "experimentalApi" => true } })
          read_rpc(stdout, 1)
          stdin.puts(JSON.generate({ "method" => "initialized", "params" => {} }))
          stdin.flush
          write_rpc(stdin, 2, "hooks/list", { "cwds" => [@cwd] })
          response = read_rpc(stdout, 2)
          stdin.close
          wait_thr.join(1)
          response
        end
      end
    end

    def write_rpc(io, id, method, params)
      io.puts(JSON.generate({ "id" => id, "method" => method, "params" => params }))
      io.flush
    end

    def read_rpc(io, id)
      loop do
        line = io.gets
        raise EOFError, "codex app-server 提前關閉" if line.nil?

        parsed = JSON.parse(line)
        return parsed if parsed["id"] == id
      end
    end

    # 更高優先序的同名註冊＝遮蔽。判定用切片 2 的 precedence_problem，
    # 即使 payload 與本產品完全相同也必須報（看的是 id 與優先序，不是內容）。
    #
    # 讀的是**實際的專案層設定檔**。3c-2 初版這裡餵的是空快照，等於永遠回 OK、
    # 偵測不到任何真實遮蔽；那是自報健康，已修。
    def shadow_check(host, profile, config)
      observed = config.higher_precedence(@cwd)
      unobservable = observed.select { |_scope, snap| snap == :not_observable }.keys
      scannable = observed.reject { |_scope, snap| snap == :not_observable }

      if scannable.empty?
        # Codex 實測：專案層設定只帶 trust_level，沒有 MCP 覆寫可掃。
        # 照實說「這個 scope 無法觀測」，不假裝掃過了。
        return warn_("#{tag(host)}_no_shadow",
                     "#{unobservable.join(", ")} scope 無可觀測的 MCP 覆寫來源；遮蔽無法在此偵測")
      end

      problem = Contract::HostBinding.precedence_problem(scannable, profile)
      detail = "掃描 #{scannable.keys.join(", ")}"
      detail += "（#{unobservable.join(", ")} 無法觀測）" unless unobservable.empty?
      return bad("#{tag(host)}_no_shadow", "#{problem}｜#{detail}") unless problem.nil?

      ok("#{tag(host)}_no_shadow", "無遮蔽（#{detail}）")
    rescue HostConfig::DiscoveryError => e
      bad("#{tag(host)}_no_shadow", e.message[0, 120])
    end

    # --- binding / scope / cycle ----------------------------------------

    def binding_checks
      # 探針必須用**已交付**的 Host：HostConfig.hosts 是「契約認識的 Host」，
      # 其中可能含 blocked（例如 Codex），拿它去產 binding 只會得到
      # HBV1_HOST_BLOCKED_UPSTREAM——那是契約的正常狀態，不是這台機器壞了。
      probe = SessionStart.produce(
        host: probe_host, native_session_id: "doctor-probe",
        cwd: Dir.pwd, project_ref: "urn:omos:project:doctor", runtime_scope_mode: "EMPLOYEE_PRIVATE"
      )
      results = [ok("binding_bootstrap", "產出 effective_scope=#{probe["effective_scope"]}")]
      widened = begin
        SessionStart.produce(host: probe_host, native_session_id: "doctor-probe",
                             cwd: Dir.pwd, project_ref: "urn:omos:project:doctor",
                             runtime_scope_mode: "EMPLOYEE_PRIVATE",
                             project_visibility_scope: widest_scope)
        nil
      rescue SessionStart::Refused => e
        e.code
      end
      results << (widened.nil? ? bad("project_narrowing", "專案竟可擴權") :
                  ok("project_narrowing", "擴權被拒：#{widened}"))
      results
    rescue SessionStart::Refused => e
      [bad("binding_bootstrap", e.code)]
    end

    def probe_host = Contract.supported_hosts.first

    def widest_scope
      scopes = Contract.spec.dig("ownership_visibility_contract", "visibility_scopes") || {}
      scopes.max_by { |_k, v| (v["default_readers"] || []).size }&.first
    end

    # 週期連續性：同一 review_period_id 至多一次 terminal closeout。
    def cycle_checks
      return [warn_("weekly_review_continuity", "store 不存在，略過")] unless File.exist?(store_path)

      store = Store.open(store_path)
      dupes = store.db.execute(
        "SELECT review_period_id, COUNT(*) FROM closeouts WHERE is_terminal = 1 GROUP BY review_period_id HAVING COUNT(*) > 1"
      )
      total = store.db.get_first_value("SELECT COUNT(*) FROM closeouts") || 0
      store.close
      [dupes.empty? ? ok("weekly_review_continuity", "#{total} 筆 closeout，無重複 terminal") :
       bad("weekly_review_continuity", "重複 terminal：#{dupes.inspect}")]
    end

    def uninstall_metadata_check
      data = @installer.receipt
      return bad("uninstall_metadata", "找不到安裝 receipt：#{@installer.receipt_path}") if data.nil?

      required = %w[installed_at artifact_id build_source_root store_path commands hosts]
      missing = required.reject { |k| data.key?(k) }
      return bad("uninstall_metadata", "receipt 缺欄位：#{missing.inspect}") unless missing.empty?

      ok("uninstall_metadata", "receipt 完整（#{data["hosts"].keys.join(", ")}）")
    end

    def tag(host) = host.downcase.tr(" ", "_")
  end
end
