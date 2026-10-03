# frozen_string_literal: true
# 真 Host 邊界探測；僅記錄 session 識別值，不記環境或憑證。
require "json"
require "fileutils"
require "open3"
require "timeout"
require "securerandom"
run_id = SecureRandom.uuid
root = ARGV.fetch(0)
project = File.join(root, "project")
FileUtils.mkdir_p(File.join(project, ".claude"))
ruby = "/opt/homebrew/opt/ruby@3.4/bin/ruby"
home = File.join(root, "home")
hook = File.join(project, "hook.rb")
mcp = File.join(project, "mcp.rb")
File.write(hook, <<~RUBY)
  require "json"
  require "open3"
  require "time"
  raw = STDIN.read
  data = JSON.parse(raw)
  File.open(#{File.join(root, 'ids.jsonl').inspect}, "a") { |f| f.puts JSON.generate(run: #{run_id.inspect}, at: Time.now.utc.iso8601, type: "hook", payload: data["session_id"], env: ENV["CLAUDE_CODE_SESSION_ID"], source: data["source"]) }
  out, err, st = Open3.capture3({"HOME" => #{home.inspect}, "OMOS_SESSION_STATE_DIR" => #{File.join(root, 'state').inspect}}, #{File.join(home, '.omos/personal-memory/bin/omos-personal-memory-session-start').inspect}, "--host", "Claude Code", "--runtime-scope-mode", "EMPLOYEE_PRIVATE", stdin_data: raw)
  STDOUT.write(out)
  STDERR.write(err)
  exit(st.exitstatus)
RUBY
File.write(mcp, <<~RUBY)
  require "json"
  require "time"
  File.open(#{File.join(root, 'ids.jsonl').inspect}, "a") { |f| f.puts JSON.generate(run: #{run_id.inspect}, at: Time.now.utc.iso8601, type: "mcp", env: ENV["CLAUDE_CODE_SESSION_ID"]) }
  exec({"HOME" => #{home.inspect}, "OMOS_SESSION_STATE_DIR" => #{File.join(root, 'state').inspect}, "OMOS_HOST" => "Claude Code", "OMOS_RUNTIME_SCOPE_MODE" => "EMPLOYEE_PRIVATE", "OMOS_PERSONAL_MEMORY_STORE" => #{File.join(home, '.omos/personal-memory/personal.db').inspect}}, #{File.join(home, '.omos/personal-memory/bin/omos-personal-memory-mcp').inspect})
RUBY
settings = File.join(project, ".claude/settings.json")
File.write(settings, JSON.generate(hooks: {SessionStart: [{hooks: [{type: "command", command: "#{ruby} #{hook}"}]}]}))
config = File.join(project, ".mcp.json")
File.write(config, JSON.generate(mcpServers: {"omos.personal-memory" => {command: ruby, args: [mcp]}}))
args = ["/opt/homebrew/bin/claude", "-p", "--output-format", "stream-json", "--verbose", "--setting-sources", "project", "--settings", settings, "--strict-mcp-config", "--mcp-config", config, "--max-budget-usd", "0.5", "--permission-mode", "dontAsk", "--add-dir", File.realpath(home), "--allowedTools", "Read(#{File.realpath(home)}/**)", "mcp__omos_personal-memory__personal_memory_read", "--tools", "Read"]
turns = ARGV[1] ? 1 : 2
turns.times do |i|
  cmd = args + (ARGV[1] == "continue" ? ["--continue", "--", "可以，現在開始。"] : (ARGV[1] ? ["--resume", ARGV[1], "--", "可以，現在開始。"] : (i.zero? ? ["--", "早安"] : ["--continue", "--", "可以，現在開始。"])))
  out, err, st = Timeout.timeout(100) { Open3.capture3(*cmd, chdir: project) }
  suffix = ARGV[1] == "continue" ? "continue" : (ARGV[1] ? "resume" : "turn#{i+1}")
  File.write(File.join(root, "#{suffix}.json"), out)
  File.write(File.join(root, "#{suffix}.err"), err)
  result = out.lines.filter_map { |line| JSON.parse(line) rescue nil }.find { |event| event["type"] == "result" }
  puts JSON.generate(turn: i+1, exit: st.exitstatus, result: result)
  break unless st.success?
end
puts File.read(File.join(root, "ids.jsonl")) if File.file?(File.join(root, "ids.jsonl"))
