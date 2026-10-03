# frozen_string_literal: true
# 合成 HOME 完整問答；CLI wrapper 鎖死 Store，Host 本身只沿用現有登入。
require "json"
require "open3"
require "timeout"
require "fileutils"
require "sqlite3"
require "securerandom"
root = File.realpath(ARGV.fetch(0))
home = File.join(root, "home")
project = File.join(root, "project")
ruby = "/opt/homebrew/opt/ruby@3.4/bin/ruby"
store = File.join(home, ".omos/personal-memory/personal.db")
FileUtils.mkdir_p([File.join(project, ".claude"), File.join(home, "interviews")])
cli = File.join(home, ".omos/personal-memory/current/exe/omos-personal-memory")
hook = File.join(project, "hook.rb")
File.write(hook, <<~RUBY)
  require "json"
  require "open3"
  require "shellwords"
  raw = STDIN.read
  data = JSON.parse(raw)
  File.open(#{File.join(root, "ids.jsonl").inspect}, "a") { |f| f.puts JSON.generate(type: "hook", payload: data["session_id"], env: ENV["CLAUDE_CODE_SESSION_ID"], source: data["source"]) }
  out, err, st = Open3.capture3({"HOME" => #{home.inspect}, "OMOS_SESSION_STATE_DIR" => #{File.join(root, "state").inspect}}, #{File.join(home, ".omos/personal-memory/bin/omos-personal-memory-session-start").inspect}, "--host", "Claude Code", "--runtime-scope-mode", "EMPLOYEE_PRIVATE", stdin_data: raw)
  result = JSON.parse(out)
  # Host 原生的每-session Bash 環境檔；不更動 parent Host 的登入 HOME。
  env_file = ENV.fetch("CLAUDE_ENV_FILE")
  File.open(env_file, "a") { |f| f.puts "export HOME=" + Shellwords.escape(#{home.inspect}) }
  result["hookSpecificOutput"]["additionalContext"] += "\\n合成資料驗收環境：私人對答檔僅可寫在 #{File.join(home, "interviews")}。本次只處理本週，舊週不在測試範圍。"
  puts JSON.generate(result)
  STDERR.write(err)
  exit st.exitstatus
RUBY
mcp = File.join(project, "mcp.rb")
File.write(mcp, <<~RUBY)
  require "json"
  require "open3"
  File.open(#{File.join(root, "ids.jsonl").inspect}, "a") { |f| f.puts JSON.generate(type: "mcp", env: ENV["CLAUDE_CODE_SESSION_ID"]) }
  Open3.popen3({"HOME" => #{home.inspect}, "OMOS_SESSION_STATE_DIR" => #{File.join(root, "state").inspect}, "OMOS_HOST" => "Claude Code", "OMOS_RUNTIME_SCOPE_MODE" => "EMPLOYEE_PRIVATE", "OMOS_PERSONAL_MEMORY_STORE" => #{store.inspect}}, #{File.join(home, ".omos/personal-memory/bin/omos-personal-memory-mcp").inspect}) do |child_in, child_out, child_err, waiter|
    forward_out = Thread.new { STDOUT.sync = true; IO.copy_stream(child_out, STDOUT) }
    forward_err = Thread.new { IO.copy_stream(child_err, STDERR) }
    STDIN.each_line do |line|
      req = JSON.parse(line) rescue {}
      params = req["params"].is_a?(Hash) ? req["params"] : {}
      # 只記 metadata 鍵名，不記工具參數、session 以外內容或憑證。
      meta = params["_meta"].is_a?(Hash) ? params["_meta"] : {}
      File.open(#{File.join(root, "protocol-keys.jsonl").inspect}, "a") { |f| f.puts JSON.generate(method: req["method"], request_keys: req.keys, param_keys: params.keys, meta_keys: meta.keys) }
      child_in.write(line); child_in.flush
    end
    child_in.close
    forward_out.join; forward_err.join
    exit waiter.value.exitstatus
  end
RUBY
settings = File.join(project, ".claude/settings.json")
config = File.join(project, ".mcp.json")
File.write(settings, JSON.generate(hooks: {SessionStart: [{hooks: [{type: "command", command: "#{ruby} #{hook}"}]}]}))
File.write(config, JSON.generate(mcpServers: {"omos.personal-memory" => {command: ruby, args: [mcp]}}))
args = ["/opt/homebrew/bin/claude", "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--setting-sources", "project", "--settings", settings, "--strict-mcp-config", "--mcp-config", config, "--max-budget-usd", "1.5", "--permission-mode", "dontAsk", "--add-dir", home, "--allowedTools", "Read(/#{home}/**)", "Edit(/#{home}/interviews/**)", "Bash(#{cli} *)", "mcp__omos_personal-memory__personal_memory_read", "mcp__omos_personal-memory__personal_memory_closeout", "--tools", "Read,Write,Bash,Skill"]
prompts = ["早安", "可以，現在開始。", "這是我刻意放的測試資料，請保留，不需要讓公司知道。請先整理給我看，先不要關帳。", "確認，照剛才整理的內容把本週回顧存起來並關帳。", "請讀回本週關帳紀錄，確認保存了我的回答。"]
db = SQLite3::Database.new(store, readonly: true)
observe = lambda do |turn|
  {turn: turn, closeouts: db.get_first_value("SELECT count(*) FROM closeouts"),
   rows: db.get_first_value("SELECT count(*) FROM memory_rows"),
   journal: db.execute("SELECT kind,count(*) FROM operation_journal GROUP BY kind").to_h,
   payloads: db.execute("SELECT payload_json FROM closeouts").map { |r| JSON.parse(r[0]) }}
end
events = File.open(File.join(root, "full-raw.jsonl"), "w")
safe = File.open(File.join(root, "full-observable.jsonl"), "w")
errors = File.open(File.join(root, "full.err"), "w")
states = File.open(File.join(root, "full-states.jsonl"), "w")
states.puts JSON.generate(observe.call(0)); states.flush
turn = 0
Open3.popen3(*args, chdir: project, pgroup: true) do |input, output, err, waiter|
  reader = Thread.new { IO.copy_stream(err, errors) }
  send_turn = lambda do |prompt|
    turn += 1
    safe.puts JSON.generate(type: "synthetic_user", turn: turn, text: prompt); safe.flush
    input.puts(JSON.generate(type: "user", message: {role: "user", content: prompt})); input.flush
  end
  send_turn.call(prompts.shift)
  begin
    Timeout.timeout(360) do
      output.each_line do |line|
        events.write(line); events.flush
        event = JSON.parse(line) rescue next
        if %w[assistant user].include?(event["type"])
          parts = Array(event.dig("message", "content")).select { |c| c.is_a?(Hash) && %w[text tool_use tool_result].include?(c["type"]) }
          safe.puts JSON.generate(type: event["type"], turn: turn, content: parts) unless parts.empty?
        end
        next unless event["type"] == "result"
        result = {type: "result", turn: turn, session_id: event["session_id"], result: event["result"], error: event["is_error"], denials: event["permission_denials"]}
        safe.puts JSON.generate(result); safe.flush
        state = observe.call(turn); states.puts JSON.generate(state); states.flush
        puts JSON.generate(result.merge(closeouts: state[:closeouts])); STDOUT.flush
        if prompts.empty? || event["is_error"] || (turn < 4 && state[:closeouts] > 0)
          input.close
          break
        end
        send_turn.call(prompts.shift)
      end
    end
  ensure
    input.close unless input.closed?
    Process.kill("TERM", -waiter.pid) if waiter.alive?
    reader.join(3)
    [events, safe, errors, states].each(&:close)
    db.close
  end
end
