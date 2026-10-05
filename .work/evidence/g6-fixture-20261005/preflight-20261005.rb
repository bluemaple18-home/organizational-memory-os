# frozen_string_literal: true
# 只驗臨時腳架：真正執行 hook、stdio MCP 與 CLI；不是真人問答驗收。
# 移除 MCP 的 Host 設定或 hook 的 Bash HOME 匯出，都必須讓此檢查失敗。
require "json"
require "open3"
require "securerandom"
require "tempfile"
require "timeout"
require "digest"

root = File.expand_path("..", __dir__)
project = File.join(root, "proj")
sandbox_home = File.join(root, "home")
formal_db = "/Users/matt/.omos/personal-memory/personal.db"
fingerprint = lambda do
  Dir.glob("#{formal_db}*").sort.to_h do |path|
    stat = File.stat(path)
    [path, [stat.size, stat.mtime.to_f, Digest::SHA256.file(path).hexdigest]]
  end
end
before = fingerprint.call
session_id = SecureRandom.uuid
env = { "CLAUDE_CODE_SESSION_ID" => session_id,
        "OMOS_HOST" => nil, "OMOS_RUNTIME_SCOPE_MODE" => nil,
        "OMOS_PERSONAL_MEMORY_STORE" => nil, "OMOS_SESSION_STATE_DIR" => nil }
mode = ARGV.fetch(0)

begin
  Tempfile.create(["bash-env-", ".sh"], __dir__) do |env_file|
    env["CLAUDE_ENV_FILE"] = env_file.path
    payload = { session_id: session_id, cwd: project,
                hook_event_name: "SessionStart", source: "startup" }
    output, error, status = Open3.capture3(env, File.join(project, "hook.sh"),
                                         stdin_data: JSON.generate(payload), chdir: project)
    raise "hook 失敗：#{error}" unless status.success?
    JSON.parse(output)
    if mode == "mcp"
      command = JSON.parse(File.read(File.join(project, ".mcp.json")))
                    .fetch("mcpServers").fetch("omos.personal-memory").fetch("command")
      Open3.popen3(env, command, chdir: project) do |input, stdout, stderr, waiter|
        errors = Thread.new { stderr.read }
        begin
          rpc = lambda do |id, method, params|
            input.puts(JSON.generate(jsonrpc: "2.0", id: id, method: method, params: params))
            input.flush
            JSON.parse(Timeout.timeout(20) { stdout.gets } || raise("MCP 無回應"))
          end
          init = rpc.call(1, "initialize", { protocolVersion: "2024-11-05", capabilities: {},
                                            clientInfo: { name: "g6-fixture-preflight", version: "1" } })
          raise "MCP 初始化失敗：#{init}" if init["error"]
          input.puts(JSON.generate(jsonrpc: "2.0", method: "notifications/initialized"))
          input.flush
          response = rpc.call(2, "tools/call", { name: "personal_memory_read", arguments: {} })
          text = response.dig("result", "content", 0, "text").to_s
          raise "MCP 讀取失敗：#{text}" if response["error"] || response.dig("result", "isError") || !text.include?("WAL")
          puts "PASS MCP：真正 stdio 讀回 WAL 測試內容"
        ensure
          input.close unless input.closed?
          unless waiter.join(5)
            Process.kill("TERM", waiter.pid)
            waiter.join
          end
          warn errors.value unless errors.value.empty?
        end
      end
    elsif mode == "cli"
      # 未確認 HOME 已隔離前，絕不啟動任何產品 CLI。
      actual_home, error, status = Open3.capture3(env, "/bin/bash", "--noprofile", "--norc", "-c",
                                                 '. "$1"; printf "%s" "$HOME"', "preflight", env_file.path)
      raise "Bash HOME 未隔離；已阻止 CLI 執行：#{actual_home}" unless status.success? && actual_home == sandbox_home
      cli = File.join(sandbox_home, ".omos/personal-memory/current/exe/omos-personal-memory")
      %w[due history].each do |operation|
        result, error, status = Open3.capture3(env, "/bin/bash", "--noprofile", "--norc", "-c",
                                               '. "$1"; exec "$2" review "$3"', "preflight", env_file.path, cli, operation,
                                               chdir: project)
        raise "CLI #{operation} 失敗：#{result} #{error}" unless status.success?
        raise "CLI due 沒讀到 WAL" if operation == "due" && !result.include?("WAL")
        puts "PASS CLI #{operation}：#{result.lines.first.to_s.strip}"
      end
    else
      raise "只接受 mcp 或 cli"
    end
  end
ensure
  raise "正式資料庫發生變動" unless fingerprint.call == before
  puts "PASS 正式資料庫及 sidecar：檔案集合、大小、mtime、SHA256 不變"
end
