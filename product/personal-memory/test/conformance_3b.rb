# frozen_string_literal: true
#
# 切片 3b conformance：對**實物**驗收。
#
# 不是模擬 MCP、不是直接呼叫 server 物件——這裡真的 spawn 一個
# omos-personal-memory-mcp 子進程，用真的 stdio JSON-RPC 跟它講話，
# 寫進真的 SQLite，再用**獨立的連線**把資料讀回來確認。
#
# Host 設定探索一律在假 HOME 進行，不碰使用者的正式設定（3b 唯讀，
# 連寫入路徑都還不存在——安裝是 3c）。

require "json"
require "tmpdir"
require "fileutils"
require "open3"
require "sqlite3"
require "rbconfig"
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "omos/version_guard"
OMOS::VersionGuard.assert!
require "omos/host_config"
require "omos/session_start"
require_relative "support"

C = Support::Checks.new("3b conformance")
F = Support::Fixtures
L1 = F.link_id("b1")
R1 = F.record_id("01")


Dir.mktmpdir("omos-3b") do |dir|
  store = File.join(dir, "personal.db")

  # --- SessionStart 產出 binding（推導委派切片 2 evaluator）---
  binding = OMOS::SessionStart.produce(
    host: "Claude Code", native_session_id: "claude-session-3b", cwd: File.join(dir, "projA"),
    project_ref: "urn:omos:project:a", runtime_scope_mode: "EMPLOYEE_PRIVATE"
  )
  C.check("SessionStart 產出 binding", binding["effective_scope"], binding["effective_scope"] == "SELF_ONLY")

  codex_binding = OMOS::SessionStart.produce(
    host: "Codex", native_session_id: "codex-session-3b", cwd: File.join(dir, "projA"),
    project_ref: "urn:omos:project:a", runtime_scope_mode: "EMPLOYEE_PRIVATE"
  )
  C.check("Codex 重新納入 delivered host，SessionStart 可產 binding",
          codex_binding["executor_ref"].to_s, codex_binding["executor_ref"] == "Codex")

  unknown = begin
    OMOS::SessionStart.produce(host: "DeepSeek Harness", native_session_id: "s", cwd: dir,
                               project_ref: "p", runtime_scope_mode: "EMPLOYEE_PRIVATE")
    nil
  rescue OMOS::SessionStart::Refused => e
    e.code
  end
  C.check("完全不認識的 Host 回的是 HOST_NOT_SUPPORTED，與 blocked 分得開", unknown.to_s,
          unknown == "HBV1_HOST_NOT_SUPPORTED")

  widened = begin
    OMOS::SessionStart.produce(host: "Claude Code", native_session_id: "s", cwd: dir,
                               project_ref: "p", runtime_scope_mode: "EMPLOYEE_PRIVATE",
                               project_visibility_scope: "WORK_CONTEXT_PARTICIPANTS")
    nil
  rescue OMOS::SessionStart::Refused => e
    e.code
  end
  C.check("專案不得擴權", widened, widened == "HBV1_PROJECT_SCOPE_WIDENS_BASELINE")

  # --- 真的跑 SessionStart hook（真 Host 的 stdin 形狀），再 spawn MCP server ---
  #
  # Claude Code 的既有 PROCESS_ENV happy path 保留；Codex 的 MCP_REQUEST_META
  # 路徑在後段以真 JSON-RPC `_meta.threadId` 另外驗。
  state_dir = File.join(dir, "state")
  proj = File.join(dir, "projA")
  FileUtils.mkdir_p(proj)
  # hook 會讀 `~/.omos`，所以一定要把 HOME 導到沙箱——否則會動到執行者的
  # 真實家目錄（實際發生過）。
  hook_home = File.join(dir, "hook-home")
  FileUtils.mkdir_p(hook_home)
  # MCP server 會讀 `~/.omos` 的 install receipt 取 personal_identity，
  # 所以沙箱 HOME 要先長得像一個裝好的環境（見 MCPClient 的 home: 必填）。
  mcp_home = Support::FakeHome.seed_install_receipt(hook_home)
  sid = "claude-session-3b"
  hook_out, _hook_err, hook_st = Support.run_session_start(
    host: "Claude Code", session_id: sid, cwd: proj, state_dir: state_dir, home: hook_home
  )
  C.check("SessionStart hook 吃真 Host stdin 並成功", "exit=#{hook_st.exitstatus}",
          hook_st.success? && hook_out.include?("hookSpecificOutput"))

  no_sid_out, no_sid_err, no_sid_st = Support.run_session_start(
    host: "Claude Code", session_id: "", cwd: proj, state_dir: state_dir, home: hook_home
  )
  C.check("stdin 缺 session_id 時 hook 明確拒絕", (no_sid_err + no_sid_out).strip[0, 40],
          !no_sid_st.success? && (no_sid_err + no_sid_out).include?("MISSING_HOST_SESSION_ID"))

  client = Support::MCPClient.new(store, home: mcp_home, host: "Claude Code", cwd: proj, state_dir: state_dir,
                                  session_id: sid, handshake: false)
  init = client.rpc("initialize", { "protocolVersion" => "2024-11-05",
                                        "capabilities" => {},
                                        "clientInfo" => { "name" => "conformance", "version" => "0" } })
  C.check("MCP initialize 握手", init&.dig("result", "serverInfo", "name").to_s,
        init&.dig("result", "serverInfo", "name") == "omos-personal-memory")
  client.notify("notifications/initialized")

  tools = client.rpc("tools/list")
  names = (tools&.dig("result", "tools") || []).map { |t| t["name"] }.sort
  # **逐一列舉，不用「至少包含」。** 工具清單是模型能碰到的全部表面，
  # 多一支就是多一條授權路徑，所以這條斷言的價值在於「變多時一定要有人
  # 明確改它」。2026-10-05 升格三支（verify／acceptance_question／accept）
  # 就是這樣被擋下來、再明確放進期望值的。
  C.check("tools/list 暴露十二個 tool（capture／升格三支／召回／更正四支）", names.inspect,
        names == %w[personal_memory_accept personal_memory_acceptance_question
                    personal_memory_apply_correction personal_memory_capture
                    personal_memory_closeout personal_memory_correction_question
                    personal_memory_propose_correction personal_memory_read
                    personal_memory_recall personal_memory_verify
                    personal_memory_verify_correction personal_memory_write])

  # binding 不再是 tool 參數——模型連提供的欄位都沒有。
  write_schema = (tools&.dig("result", "tools") || []).find { |t| t["name"] == "personal_memory_write" }
  schema_props = (write_schema&.dig("inputSchema", "properties") || {}).keys.sort
  C.check("tool schema 不含 host_session_binding（模型無從提供）", schema_props.inspect,
          !schema_props.include?("host_session_binding"))

  _, wrote = client.call_tool("personal_memory_write",
                              { "kind" => "MemorySupportLink",
                                "resource" => F.link_body(L1, R1), "idempotency_key" => "k-l1" })
  C.check("MCP 合法寫入", wrote.is_a?(Hash) ? wrote["status"] : wrote.to_s,
        wrote.is_a?(Hash) && wrote["status"] == "WROTE")

  # 本體不合既有 resource 契約 → 被拒
  bad = F.link_body("urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000b9", R1)
  bad["anchor_resolution"] = "AMBIGUOUS"
  _, refused = client.call_tool("personal_memory_write",
                                { "kind" => "MemorySupportLink",
                                  "resource" => bad, "idempotency_key" => "k-bad" })
  C.check("MCP 寫入被既有治理 evaluator 拒絕",
        refused.is_a?(Hash) ? refused["code"] : refused.to_s,
        refused.is_a?(Hash) && refused["code"] == "PMR_ROW_RESOURCE_FAILS_RESOURCE_CONTRACT")

  # 模型即使硬塞 binding 參數也無效：schema 未宣告，server 一律用自己建構的。
  _, ignored = client.call_tool("personal_memory_read",
                                { "host_session_binding" => { "executor_ref" => "Hermes",
                                                              "executor_session_ref" => "forged" } })
  C.check("模型硬塞的 binding 參數被忽略（server 用自己建構的）",
          ignored.is_a?(Array) ? "以 server binding 正常回應" : ignored.to_s,
          ignored.is_a?(Array))

  _, rows = client.call_tool("personal_memory_read", {})
  C.check("MCP 讀回", rows.is_a?(Array) ? rows.size : rows.to_s, rows.is_a?(Array) && rows.size == 1)

  client.close

  # 沒有 session 記錄（有 native session id，但 hook 沒落地過這一個）：
  # server 建不出 binding，必須 fail closed。
  other = File.join(dir, "no-session")
  FileUtils.mkdir_p(other)
  lone = Support::MCPClient.new(store, home: mcp_home, host: "Claude Code", cwd: other, state_dir: state_dir,
                                session_id: "claude-session-3b-no-record")
  lone_res = lone.read
  lone.close
  C.check("無 SessionStart 記錄的 native session 一律 fail closed",
          lone_res.is_a?(Hash) ? lone_res["code"] : lone_res.to_s,
          lone_res.is_a?(Hash) && lone_res["code"] == "MCP_NO_SESSION_RECORD")

  # Codex：command SessionStart 先落 state；MCP server 啟動後仍 fail closed，
  # 直到 trusted SessionStart mcp_tool call 帶 Host 注入的 `_meta.threadId`。
  codex_sid = "codex-session-3b"
  codex_hook_out, _codex_hook_err, codex_hook_st = Support.run_session_start(
    host: "Codex", session_id: codex_sid, cwd: proj, state_dir: state_dir, home: hook_home
  )
  C.check("Codex command SessionStart 先落可信 session state",
          "exit=#{codex_hook_st.exitstatus}", codex_hook_st.success? && codex_hook_out.include?("hookSpecificOutput"))

  codex_client = Support::MCPClient.new(store, home: mcp_home, host: "Codex", cwd: proj, state_dir: state_dir,
                                        handshake: false)
  codex_init = codex_client.rpc("initialize", { "protocolVersion" => "2024-11-05",
                                                 "capabilities" => {},
                                                 "clientInfo" => { "name" => "Codex", "version" => "0" } })
  codex_client.notify("notifications/initialized")
  C.check("Codex MCP initialize 握手", codex_init&.dig("result", "serverInfo", "name").to_s,
          codex_init&.dig("result", "serverInfo", "name") == "omos-personal-memory")

  codex_tools = codex_client.rpc("tools/list")
  codex_names = (codex_tools&.dig("result", "tools") || []).map { |t| t["name"] }.sort
  C.check("Codex 額外暴露 SessionStart bind tool", codex_names.inspect,
          codex_names == %w[personal_memory_accept personal_memory_acceptance_question
                            personal_memory_apply_correction personal_memory_bind_session
                            personal_memory_capture personal_memory_closeout
                            personal_memory_correction_question
                            personal_memory_propose_correction personal_memory_read
                            personal_memory_recall personal_memory_verify
                            personal_memory_verify_correction personal_memory_write])

  pre_bind = codex_client.read
  C.check("Codex bind 前 read fail closed", pre_bind.is_a?(Hash) ? pre_bind["code"] : pre_bind.to_s,
          pre_bind.is_a?(Hash) && pre_bind["code"] == "MCP_HOST_BIND_REQUIRED")

  _, missing_meta = codex_client.call_tool("personal_memory_bind_session", {})
  C.check("Codex bind 缺 Host request metadata 明確拒絕",
          missing_meta.is_a?(Hash) ? missing_meta["code"] : missing_meta.to_s,
          missing_meta.is_a?(Hash) && missing_meta["code"] == "MCP_REQUEST_THREAD_ID_MISSING")

  # 這條是整張 EMEM-11b 的核心威脅：**模型不得自報 session 身分**。
  # 9/20 擋下 Codex 的理由就是「server 無從分辨呼叫來源」；現在的隔離靠的是
  # bind tool 的 input_schema 為空——模型連一個可以塞 session id 的欄位都沒有，
  # threadId 只能來自 Host 注入的 `_meta`。
  #
  # 反證：若日後有人為了方便在 schema 加一個 threadId 參數，或讓 call 去讀
  # arguments，這條會轉紅。
  bind_schema = (codex_tools&.dig("result", "tools") || [])
                .find { |t| t["name"] == "personal_memory_bind_session" }
                &.dig("inputSchema")
  C.check("bind tool 不接受任何參數（模型沒有地方可以塞 session id）",
          bind_schema.inspect,
          bind_schema.is_a?(Hash) &&
          (bind_schema["properties"] || {}).empty? &&
          (bind_schema["required"] || []).empty?)

  _, self_reported = codex_client.call_tool("personal_memory_bind_session",
                                            { "threadId" => codex_sid,
                                              "session_id" => codex_sid })
  C.check("模型把 threadId 塞進 arguments 不會被採信（仍要求 Host 注入的 _meta）",
          self_reported.is_a?(Hash) ? self_reported["code"] : self_reported.to_s,
          self_reported.is_a?(Hash) && self_reported["code"] == "MCP_REQUEST_THREAD_ID_MISSING")

  _, forged = codex_client.call_tool("personal_memory_bind_session",
                                     { "threadId" => codex_sid },
                                     meta: { "threadId" => "codex-session-does-not-exist" })
  C.check("arguments 不得覆寫 Host 注入的 _meta.threadId",
          forged.is_a?(Hash) ? forged["code"] : forged.to_s,
          forged.is_a?(Hash) && forged["code"] == "MCP_NO_SESSION_RECORD")

  _, wrong_meta = codex_client.call_tool("personal_memory_bind_session", {},
                                          meta: { "threadId" => "codex-session-does-not-exist" })
  C.check("Codex bind 的 threadId 找不到同 session state 時 fail closed",
          wrong_meta.is_a?(Hash) ? wrong_meta["code"] : wrong_meta.to_s,
          wrong_meta.is_a?(Hash) && wrong_meta["code"] == "MCP_NO_SESSION_RECORD")

  _, bound = codex_client.call_tool("personal_memory_bind_session", {},
                                     meta: { "threadId" => codex_sid })
  C.check("Codex 以 Host 注入 _meta.threadId 建立 binding",
          bound.is_a?(Hash) ? bound["status"] : bound.to_s,
          bound.is_a?(Hash) && bound["status"] == "BOUND" && bound["executor_ref"] == "Codex")

  codex_link = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000bb"
  _, codex_write = codex_client.call_tool("personal_memory_write",
                                          { "kind" => "MemorySupportLink",
                                            "resource" => F.link_body(codex_link, R1),
                                            "idempotency_key" => "k-codex-write" })
  codex_read = codex_client.read
  codex_client.close
  C.check("Codex bind 後可經同一 Runtime 寫入",
          codex_write.is_a?(Hash) ? codex_write["status"] : codex_write.to_s,
          codex_write.is_a?(Hash) && codex_write["status"] == "WROTE")
  C.check("Codex bind 後可讀回自己寫入的 same-store 資料",
          codex_read.is_a?(Array) ? codex_read.size : codex_read.to_s,
          codex_read.is_a?(Array) && codex_read.any? { |r| r["row_id"] == codex_link })
  C.check("cross-host：Codex 可讀到 Claude Code 先前寫入", "",
          codex_read.is_a?(Array) && codex_read.any? { |r| r["row_id"] == L1 })

  claude_again = Support::MCPClient.new(store, home: mcp_home, host: "Claude Code", cwd: proj, state_dir: state_dir,
                                        session_id: sid)
  claude_after_codex = claude_again.read
  claude_again.close
  C.check("cross-host：Claude Code 重連後可讀到 Codex 寫入", "",
          claude_after_codex.is_a?(Array) && claude_after_codex.any? { |r| r["row_id"] == codex_link })

  # Runtime 層的保證（不依賴 tool schema）：MCP surface 少了 binding 必須以
  # 契約錯誤碼拒絕。
  require "omos/runtime"
  rt_probe = OMOS::Runtime.open(File.join(dir, "probe.db"))
  runtime_missing = begin
    rt_probe.read_rows(surface: OMOS::Runtime::SURFACES[:mcp])
    nil
  rescue OMOS::Runtime::Rejected => e
    e.code
  end
  C.check("Runtime 層：MCP surface 無 binding 被拒", runtime_missing.to_s,
        runtime_missing == "PMR_MCP_OPERATION_MISSING_HOST_BINDING")

  # Codex 解封後，Runtime 授權集合與 bootstrap delivery 集合重新一致。
  codex_runtime_binding = {
    "executor_ref" => "Codex", "executor_session_ref" => "codex-probe-001",
    "cwd" => proj, "project_ref" => "urn:omos:project:a", "effective_scope" => "SELF_ONLY"
  }
  codex_runtime_problem = OMOS::Contract.binding_problem(codex_runtime_binding)
  rt_probe.store.close
  C.check("Runtime 層：Codex 合法 binding 已重新納入授權集合", codex_runtime_problem.inspect,
          codex_runtime_problem.nil?)

  # --- 以獨立連線直接查資料庫確認（不信 server 的自我回報）---
  db = SQLite3::Database.new(store)
  landed = db.execute("SELECT row_id FROM memory_rows ORDER BY rowid").flatten
  surfaces = db.execute("SELECT DISTINCT surface FROM operation_journal").flatten.sort
  db.close
  # repair-04 P2：事後 conformance oracle 必須與 Runtime 授權閘用**同一組**
  # host set。先前 oracle 吃 known_hosts，於是把這份 journal 的 MCP binding
  # 換成 blocked host 之後仍被判合法——真正的 Runtime 早就擋住了，但「證據」
  # 與「授權」對不起來，事後看 journal 會得到錯的結論。
  mcp_log = OMOS::Runtime.open(store)
  real_log = mcp_log.operation_log
  mcp_log.store.close
  C.check("真實 MCP journal 通過事後 oracle", OMOS::Contract.runtime_log_problem(real_log).inspect,
          OMOS::Contract.runtime_log_problem(real_log).nil?)

  codex_log = JSON.parse(JSON.generate(real_log))
  rewritten = 0
  codex_log.fetch("operations").each do |op|
    next unless op["host_session_binding"].is_a?(Hash)

    op["host_session_binding"]["executor_ref"] = "Codex"
    rewritten += 1
  end
  codex_log_problem = OMOS::Contract.runtime_log_problem(codex_log)
  C.check("Codex journal 已被事後 oracle 接受（與 Runtime 授權同一組 host set）",
          "改寫 #{rewritten} 筆 binding → #{codex_log_problem.inspect}",
          rewritten.positive? && codex_log_problem.nil?)

  C.check("獨立連線查資料表：Claude + Codex 兩筆合法寫入都落地", landed.inspect,
          landed == [L1, codex_link])
  rejected_id = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000b9"
  C.check("被拒絕的治理負例完全沒落地", landed.inspect, !landed.include?(rejected_id))
  C.check("journal 記錄的 surface 為 LOCAL_STDIO_MCP", surfaces.inspect, surfaces == ["LOCAL_STDIO_MCP"])

  # --- CLI 與 MCP 共用同一個 store、同一套治理 ---
  cli = File.expand_path("../exe/omos-personal-memory", __dir__)
  out, _err, status = Open3.capture3(cli, "read", "--store", store)
  C.check("CLI 讀得到 MCP 寫入的那一列", out.strip.split("\t").last.to_s,
        status.success? && out.include?(L1))

  # --- Host 設定探索：假 HOME，不碰使用者正式設定 ---
  fake_home = File.join(dir, "home")
  FileUtils.mkdir_p(File.join(fake_home, ".codex"))
  FileUtils.mkdir_p(File.join(fake_home, ".claude"))
  # Host 原生形狀：hook 是 event → matcher group → handler[]，handler 無 id。
  File.write(File.join(fake_home, ".codex/config.toml"), <<~TOML)
    [mcp_servers.foreign-tool]
    command = "foreign"

    [[hooks.SessionStart]]

    [[hooks.SessionStart.hooks]]
    type = "command"
    command = "foreign-boot"
  TOML
  File.write(File.join(fake_home, ".claude.json"),
             JSON.generate({ "mcpServers" => { "foreign-tool" => { "command" => "foreign" } } }))
  File.write(File.join(fake_home, ".claude/settings.json"),
             JSON.generate({ "hooks" => { "SessionStart" =>
                             [{ "hooks" => [{ "type" => "command", "command" => "foreign-boot" }] }] } }))

  codex = OMOS::HostConfig.new("Codex", home: fake_home)
  snap = codex.snapshot
  C.check("Codex 設定探索讀到實際 TOML 的 mcp_servers", snap["mcp_entries"].keys.inspect,
        snap["mcp_entries"].keys == ["foreign-tool"])
  C.check("Codex 設定探索讀到三層 [[hooks.SessionStart.hooks]]",
        snap["session_start_hooks"].map { |h| h["command_ref"] }.inspect,
        snap["session_start_hooks"].map { |h| h["command_ref"] } == ["foreign-boot"])
  C.check("未安裝時既有 evaluator 回報 MCP 缺漏", codex.own_registration_problem.to_s,
        codex.own_registration_problem == "HBV1_EFFECTIVE_MCP_MISSING_OR_DRIFTED")

  claude = OMOS::HostConfig.new("Claude Code", home: fake_home)
  csnap = claude.snapshot
  C.check("Claude Code 的 MCP 與 hook 在不同檔案，兩者都讀到",
        "#{csnap["mcp_entries"].keys.inspect} / #{csnap["session_start_hooks"].map { |h| h["command_ref"] }.inspect}",
        csnap["mcp_entries"].keys == ["foreign-tool"] &&
        csnap["session_start_hooks"].map { |h| h["command_ref"] } == ["foreign-boot"])

  # 設定壞掉要明確失敗，不得 silent fallback 成「沒有註冊」
  File.write(File.join(fake_home, ".claude.json"), "{ this is not json")
  broken = begin
    OMOS::HostConfig.new("Claude Code", home: fake_home).snapshot
    nil
  rescue OMOS::HostConfig::DiscoveryError => e
    e.message
  end
  C.check("設定檔壞掉會明確失敗", broken.to_s[0, 40], !broken.nil?)

  # --- 回歸檢查：入口不得依賴使用者的 PATH ---
  #
  # 實測過的失敗模式：`#!/usr/bin/env ruby` 在乾淨 PATH 下會找到 macOS 系統
  # Ruby 2.6，載入為 3.4 編譯的原生 gem 後 SIGILL（exit 132）且毫無輸出；
  # 而 Ruby 端的版本守衛救不了，因為含新語法的檔案在 2.6 會先 parse 失敗，
  # 守衛沒有機會執行。Host 啟動 MCP server 用的就是這樣一條命令，所以
  # 版本解析必須發生在 Ruby 之外。
  clean = { "PATH" => "/usr/bin:/bin", "HOME" => ENV["HOME"] }
  cli_exe = File.expand_path("../exe/omos-personal-memory", __dir__)
  out_clean, _e, st_clean = Open3.capture3(clean, cli_exe, "--help", unsetenv_others: true)
  C.check("CLI 入口在乾淨 PATH 下可用", "exit=#{st_clean.exitstatus}",
        st_clean.success? && out_clean.include?("用法"))

  mcp_exe = File.expand_path("../exe/omos-personal-memory-mcp", __dir__)
  handshake = JSON.generate({ "jsonrpc" => "2.0", "id" => 1, "method" => "initialize",
                              "params" => { "protocolVersion" => "2024-11-05", "capabilities" => {},
                                            "clientInfo" => { "name" => "t", "version" => "0" } } })
  mcp_out, = Open3.capture3(clean.merge("OMOS_PERSONAL_MEMORY_STORE" => File.join(dir, "clean.db")),
                            mcp_exe, stdin_data: handshake + "\n", unsetenv_others: true)
  C.check("MCP 入口在乾淨 PATH 下完成握手",
        (JSON.parse(mcp_out.lines.first.to_s)["result"] || {}).dig("serverInfo", "name").to_s,
        mcp_out.lines.first.to_s.include?("omos-personal-memory"))

  bad_out, bad_err, bad_st = Open3.capture3(clean.merge("OMOS_RUBY" => "/usr/bin/ruby"),
                                            cli_exe, "--help", unsetenv_others: true)
  # Slice B repair-01：呼叫端的 bundler 環境不得影響 ABI probe。
  #
  # sanitization 原本放在 wrapper source pinned-ruby.sh **之後**，但 ABI probe
  # 就在那支腳本裡執行——於是 caller 的 RUBYOPT=-rbundler/setup 與
  # BUNDLE_GEMFILE 會讓 probe 在別人的 bundler 環境下啟動，產生**假的 ABI
  # 不符**。修復前實測輸出正是「找不到 ABI 相容的 Ruby」。
  hostile_dir = File.join(dir, "hostile-bundler")
  FileUtils.mkdir_p(hostile_dir)
  File.write(File.join(hostile_dir, "Gemfile"),
             "source \"https://rubygems.org\"\ngem \"this_gem_does_not_exist_anywhere\"\n")
  hostile_env = { "RUBYOPT" => "-rbundler/setup",
                  "BUNDLE_GEMFILE" => File.join(hostile_dir, "Gemfile") }
  h_out, h_err, h_st = Open3.capture3(hostile_env, cli_exe, "--help")
  C.check("繼承的敵意 RUBYOPT／BUNDLE_GEMFILE 不影響 ABI probe 與執行",
        h_st.success? ? "exit=0" : (h_err + h_out).lines.first.to_s.strip[0, 50],
        h_st.success? && h_out.include?("用法"))

  # Slice B：判準由版本字串改為 ABI 相容，訊息也必須說明**實際**的不符原因，
  # 並帶出 artifact 需要的 ABI——只說「版本不對」對使用者沒有幫助。
  C.check("指定不合格的 OMOS_RUBY 會當場失敗，不靜默改用別的",
        "exit=#{bad_st.exitstatus}",
        !bad_st.success? && (bad_err + bad_out).include?("ABI 與本 artifact 不符") &&
        (bad_err + bad_out).include?("ABI #{RbConfig::CONFIG["ruby_version"]}"))

  # --- 3b 邊界：唯讀，不得有任何 Host 設定寫入路徑 ---
  src = File.read(File.expand_path("../lib/omos/host_config.rb", __dir__))
  writes = src.scan(/File\.(write|open)\(|FileUtils\.(mv|cp|rm)/).flatten.compact
  C.check("host_config 無任何寫入呼叫（安裝屬 3c）", writes.inspect, writes.empty?)
end

# B1：真 MCP stdio 消費 A 的 bounded projection，沒有第二份 tuple filter。
# 每個 MCP 子進程皆以專屬 HOME 讀 install receipt，避免接觸真人安裝。
require "omos/inbox"
Dir.mktmpdir("omos-b1-projected-read") do |dir|
  home = Support::FakeHome.seed_install_receipt(File.join(dir, "home"))
  path = File.join(dir, "personal.db")
  state_dir = File.join(dir, "state")
  rt = OMOS::Runtime.open(path)
  fixtures = [
    [F::EMP, F::TENANT, "本安裝可讀的繁中記憶", "own"],
    ["urn:omos:employee:another", F::TENANT, "另一位使用者的內容", "other-owner"],
    [F::EMP, "another-tenant", "另一個 tenant 的內容", "other-tenant"]
  ].map do |owner, tenant, text, name|
    source = File.join(dir, "#{name}.md")
    File.write(source, text)
    result = OMOS::Inbox.import(rt, path, source, memory_kind: "DECISION",
                                owner_ref: owner, tenant_id: tenant)
    { id: result[:candidate_id], text: text }
  end
  read_count = lambda do
    rt.store.db.get_first_value("SELECT COUNT(*) FROM operation_journal WHERE kind = 'STORE_READ'")
  end
  receipt_path = File.join(home, ".omos/personal-memory/install-receipt.json")
  good_receipt = File.read(receipt_path)

  ["Claude Code", "Codex"].each do |host|
    sid = "b1-#{host.delete(' ')}"
    _, _, hook_status = Support.run_session_start(
      host: host, session_id: sid, cwd: dir, state_dir: state_dir, home: home
    )
    raise "B1 #{host} 測試 hook 失敗" unless hook_status.success?

    client = Support::MCPClient.new(path, home: home, host: host, cwd: dir,
                                    state_dir: state_dir, session_id: sid)
    begin
      if host == "Codex"
        before = read_count.call
        denied = client.read
        C.check("B1 #{host} bind 前拒絕且不留 STORE_READ", denied.inspect,
                denied.is_a?(Hash) && denied["code"] == "MCP_HOST_BIND_REQUIRED" &&
                read_count.call == before)
        _, bound = client.call_tool("personal_memory_bind_session", {}, meta: { "threadId" => sid })
        raise "B1 Codex bind 失敗" unless bound.is_a?(Hash) && bound["status"] == "BOUND"
      end

      schema = client.rpc("tools/list").dig("result", "tools")
                     .find { |t| t["name"] == "personal_memory_read" }.fetch("inputSchema")
      C.check("B1 #{host} read schema 不接受模型身分參數", schema.inspect,
              schema.fetch("properties", {}).empty? && schema.fetch("required", []).empty?)
      before = read_count.call
      rows = client.read
      own = rows.is_a?(Array) && rows.find { |r| r["row_id"] == fixtures[0][:id] }
      C.check("B1 #{host} 真 stdio 讀到 Candidate 原文與 resource", "",
              own.is_a?(Hash) && own["kind"] == "PersonalMemoryCandidate" &&
              own.dig("resource", "content", "statement_or_structured_content") == fixtures[0][:text])
      C.check("B1 #{host} 不回傳其他 owner 或 tenant 的內容與列", "",
              rows.is_a?(Array) && rows.size == 2 &&
              fixtures.drop(1).none? { |f| JSON.generate(rows).include?(f[:id]) || JSON.generate(rows).include?(f[:text]) })
      C.check("B1 #{host} 真 stdio 成功讀取只增加一筆 STORE_READ", "",
              read_count.call == before + 1)

      _, injected = client.call_tool("personal_memory_read", {
        "identity" => { "employee_owner_ref" => "urn:omos:employee:another", "tenant_id" => F::TENANT },
        "owner" => "urn:omos:employee:another", "tenant_id" => "another-tenant"
      })
      C.check("B1 #{host} arguments 不能覆寫 receipt identity", "", injected == rows)
    ensure
      client.close
    end
  end

  # 重啟 server 才重新 load receipt；所有變更只發生在沙箱 HOME。
  [
    ["缺 receipt", nil, "MCP_MISSING_INSTALL_IDENTITY"],
    ["壞 JSON", "{", "MCP_MISSING_INSTALL_IDENTITY"],
    ["缺 owner", JSON.generate({ "personal_identity" => { "tenant_id" => F::TENANT } }), "PMR_READ_IDENTITY_INCOMPLETE"],
    ["缺 tenant", JSON.generate({ "personal_identity" => { "employee_owner_ref" => F::EMP } }), "PMR_READ_IDENTITY_INCOMPLETE"]
  ].each do |label, bytes, code|
    bytes.nil? ? FileUtils.rm_f(receipt_path) : File.write(receipt_path, bytes)
    before = read_count.call
    client = Support::MCPClient.new(path, home: home, host: "Claude Code", cwd: dir,
                                    state_dir: state_dir, session_id: "b1-ClaudeCode")
    begin
      reply = client.read
      C.check("B1 receipt #{label} 拒絕且不讀內容／不留 STORE_READ", "",
              reply.is_a?(Hash) && reply["code"] == code && read_count.call == before &&
              fixtures.none? { |f| JSON.generate(reply).include?(f[:text]) })
    ensure
      client.close
    end
  end
  File.write(receipt_path, good_receipt)
  rt.store.close
end

# B2 library 接線：使用 A 的真實授權；觀測 wrapper 不替代判定。
require "omos/inbox"
Dir.mktmpdir("omos-b2-import-binding") do |dir|
  path = File.join(dir, "personal.db")
  src = File.join(dir, "capture.md")
  File.write(src, "B2 接線測試，尚未代表 MCP capture 已交付。")
  rt = OMOS::Runtime.open(path)
  binding = OMOS::SessionStart.produce(
    host: "Claude Code", native_session_id: "b2-binding", cwd: dir,
    project_ref: "urn:omos:project:b2", runtime_scope_mode: "EMPLOYEE_PRIVATE"
  )
  args = { memory_kind: "DECISION", owner_ref: F::EMP, tenant_id: "t-acme",
           surface: OMOS::Runtime::SURFACES[:mcp], binding: binding }
  missing = begin
    OMOS::Inbox.import(rt, path, src, **args.merge(surface: "UNKNOWN"))
    nil
  rescue OMOS::Runtime::Rejected => e
    e.code
  end
  C.check("B2 未知 surface 經真授權拒絕且零 snapshot／row", missing.to_s,
          missing == "PMR_SURFACE_NOT_IN_CLOSED_ENUM" &&
          !Dir.exist?(OMOS::EvidenceSnapshot.root(path)) && rt.store.rows.empty?)

  ["DECISION", nil].each do |kind|
    refused = begin
      OMOS::Inbox.import(rt, path, src, **args.merge(memory_kind: kind, binding: nil))
      nil
    rescue OMOS::Runtime::Rejected => e
      e.code
    end
    C.check("B2 授權拒絕先於 snapshot（kind=#{kind.inspect}）", refused.to_s,
            refused == "PMR_MCP_OPERATION_MISSING_HOST_BINDING" &&
            !Dir.exist?(OMOS::EvidenceSnapshot.root(path)) && rt.store.rows.empty?)
  end

  events = []
  original_authorize = rt.method(:authorize_capture!)
  rt.define_singleton_method(:authorize_capture!) do |**auth|
    events << [:authorize, auth, Dir.exist?(OMOS::EvidenceSnapshot.root(path))]
    original_authorize.call(**auth)
  end
  original_write = rt.method(:write_row)
  rt.define_singleton_method(:write_row) do |**kw|
    events << [:write, kw[:binding], kw[:surface]]
    original_write.call(**kw)
  end
  result = OMOS::Inbox.import(rt, path, src, **args)
  C.check("B2 接線先呼叫授權再捕捉、兩次寫入完整傳遞 binding", "真 Runtime 授權",
          events.first == [:authorize, { surface: args[:surface], binding: binding }, false] &&
          events.drop(1) == Array.new(2) { [:write, binding, OMOS::Runtime::SURFACES[:mcp]] } &&
          result[:status] == "CANDIDATE_PROPOSED")
  C.check("B2 接線仍只產生 SupportLink 與 PROPOSED Candidate", "",
          rt.store.rows.map { |r| r[:kind] }.sort == %w[MemorySupportLink PersonalMemoryCandidate] &&
          rt.store.rows.find { |r| r[:kind] == "PersonalMemoryCandidate" }[:resource]["candidate_status"] == "PROPOSED")
  rt.store.close
end

# B2 真 stdio：不假冒 CLI、不替換 Runtime 授權，也不使用真人 HOME。
["Claude Code", "Codex"].each do |host|
  Dir.mktmpdir("omos-b2-mcp") do |dir|
    home = Support::FakeHome.seed_install_receipt(File.join(dir, "home"))
    path = File.join(dir, "personal.db")
    state = File.join(dir, "state")
    sid = "b2-#{host.delete(' ')}"
    Support.run_session_start(host: host, session_id: sid, cwd: dir, state_dir: state, home: home)
    client = Support::MCPClient.new(path, home: home, host: host, cwd: dir,
                                    state_dir: state, session_id: sid)
    rt = OMOS::Runtime.open(path)
    args = { "text" => "B2 #{host} 的原始記憶", "profile" => "MARKDOWN_TEXT_V1", "memory_kind" => "DECISION" }
    begin
      schema = client.rpc("tools/list").dig("result", "tools")
                     .find { |t| t["name"] == "personal_memory_capture" }.fetch("inputSchema")
      C.check("B2 #{host} capture schema 不提供身分或 provenance", "",
              schema["properties"].keys.sort == %w[memory_kind profile text] &&
              schema.dig("properties", "profile", "enum") == ["MARKDOWN_TEXT_V1"])
      if host == "Codex"
        denied = client.call_tool("personal_memory_capture", args).last
        C.check("B2 Codex 未 bind capture 零 snapshot／row", denied.inspect,
                denied.is_a?(Hash) && denied["code"] == "MCP_HOST_BIND_REQUIRED" &&
                !Dir.exist?(OMOS::EvidenceSnapshot.root(path)) && rt.store.rows.empty?)
        client.call_tool("personal_memory_bind_session", {}, meta: { "threadId" => sid })
      end
      # 每一個拒絕都檢查整個 snapshot 目錄及 SQLite，不能只看回應碼。
      [
        ["未准入 profile", args.merge("profile" => "PLAIN_TEXT_V1")],
        ["空來源", args.merge("text" => "")],
        ["transient kind", args.merge("memory_kind" => "CURRENT_TASK_STATUS")]
      ].each do |label, bad|
        raw, reply = client.call_tool("personal_memory_capture", bad)
        rejected = raw&.key?("error") || raw&.dig("result", "isError") ||
                   (reply.is_a?(Hash) && reply["status"] == "REJECTED")
        C.check("B2 #{host} #{label} 零 snapshot／row", "",
                rejected && !Dir.exist?(OMOS::EvidenceSnapshot.root(path)) && rt.store.rows.empty?)
      end
      _, captured = client.call_tool("personal_memory_capture", args.merge(
        "owner_ref" => "urn:omos:employee:spoof", "tenant_id" => "spoof",
        "provenance" => { "executor_ref" => "spoof", "executor_session_ref" => "spoof" }
      ))
      C.check("B2 #{host} 真 MCP capture 產生 PROPOSED Candidate", captured.inspect,
              captured.is_a?(Hash) && captured["status"] == "CANDIDATE_PROPOSED")
      raise "B2 capture 未成功" unless captured.is_a?(Hash) && captured["content_sha256"]
      envelope = JSON.parse(File.read(File.join(
        OMOS::EvidenceSnapshot.dir_for(path, captured["content_sha256"]), OMOS::EvidenceSnapshot::ENVELOPE
      )))
      expected_binding = OMOS::SessionStart.produce(
        host: host, native_session_id: sid, cwd: dir,
        project_ref: "urn:omos:project:b2", runtime_scope_mode: "EMPLOYEE_PRIVATE"
      )
      C.check("B2 #{host} receipt 身分與真實 binding provenance 不受 arguments 覆寫", "",
              envelope["employee_owner_ref"] == F::EMP && envelope["tenant_id"] == F::TENANT &&
              envelope.dig("origin", "kind") == "MCP_TEXT" &&
              envelope.dig("origin", "capture_surface") == OMOS::Runtime::SURFACES[:mcp] &&
              envelope.dig("origin", "executor_ref") == host &&
              envelope.dig("origin", "executor_session_ref") == expected_binding["executor_session_ref"])
      rows = client.read
      candidate = rows.find { |r| r["row_id"] == captured["candidate_id"] }&.fetch("resource")
      C.check("B2 #{host} capture 後 B1 讀回原文且未升格", "",
              rows.size == 2 && candidate&.dig("content", "statement_or_structured_content") == args["text"] &&
              candidate["candidate_status"] == "PROPOSED" &&
              candidate.dig("governance", "verification_status") == "NOT_RUN" &&
              candidate.dig("governance", "acceptance_status") == "PENDING")
      _, again = client.call_tool("personal_memory_capture", args)
      C.check("B2 #{host} 重試不重複建立 row／snapshot", again.inspect,
              again["candidate_id"] == captured["candidate_id"] && again["replayed"] == true &&
              again["snapshot_replayed"] == true && rt.store.rows.size == 2 &&
              Dir.children(OMOS::EvidenceSnapshot.root(path)).size == 1)
    ensure
      client.close
    end
    # server 重啟後缺失／不完整 receipt 的 capture 也必須 fail closed。
    receipt = File.join(home, ".omos/personal-memory/install-receipt.json")
    [nil, { "personal_identity" => { "tenant_id" => F::TENANT } }].each_with_index do |body, i|
      body.nil? ? FileUtils.rm_f(receipt) : File.write(receipt, JSON.generate(body))
      client = Support::MCPClient.new(path, home: home, host: host, cwd: dir,
                                      state_dir: state, session_id: sid)
      begin
        client.call_tool("personal_memory_bind_session", {}, meta: { "threadId" => sid }) if host == "Codex"
        _, reply = client.call_tool("personal_memory_capture", args.merge("text" => "不得落盤 #{i}"))
        C.check("B2 #{host} receipt 負例 #{i} 不新增資料", "",
                reply.is_a?(Hash) && reply["status"] == "REJECTED" && rt.store.rows.size == 2 &&
                Dir.children(OMOS::EvidenceSnapshot.root(path)).size == 1)
      ensure
        client.close
      end
    end
    rt.store.close
  end
end

C.report!
