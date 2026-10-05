# frozen_string_literal: true
# 只在合成 HOME 驗證方法與 CLI 同一版本；不是模型遵從性證明。
require "minitest/autorun"
require "tmpdir"
require "json"
require "open3"
require "shellwords"
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "omos/installer"
require "omos/inbox"
require_relative "support"

class G6ReviewEntryTest < Minitest::Test
  def test_missing_claude_binding_keeps_all_tools_closed_and_explains_recovery
    Dir.mktmpdir("omos-g6-resume-") do |dir|
      home = Support::FakeHome.seed_install_receipt(File.join(dir, "home"))
      state = File.join(dir, "state")
      store = File.join(dir, "personal.db")
      original = "original-logical-session"
      fresh = "fresh-mcp-process-id"
      _, err, st = Support.run_session_start(host: "Claude Code", session_id: original,
        source: "resume", cwd: dir, state_dir: state, home: home)
      assert st.success?, err
      # 同 cwd 的原 session 已存在，MCP 必須拒絕新 ID，不得猜 latest 或接受模型自填。
      client = Support::MCPClient.new(store, home: home, host: "Claude Code", cwd: dir,
        state_dir: state, session_id: fresh)
      begin
        requests = {
          "personal_memory_read" => { "session_id" => original },
          "personal_memory_write" => { "kind" => "PersonalMemoryCandidate", "resource" => {}, "idempotency_key" => "no-write" },
          "personal_memory_capture" => { "text" => "# 不得保存", "profile" => "MARKDOWN_TEXT_V1", "memory_kind" => "DECISION" },
          "personal_memory_closeout" => { "closeout" => {} }
        }
        requests.each do |tool, args|
          response = client.call_tool(tool, args).last
          assert_equal "REFUSED", response.fetch("status"), tool
          assert_equal "MCP_NO_SESSION_RECORD", response.fetch("code"), tool
          assert_includes response.fetch("detail"), "claude --resume", tool
          refute_includes response.fetch("detail"), fresh, "不可把新 MCP ID 當原對話 ID"
          refute_includes response.fetch("detail"), original, "MCP 不得猜出另一個 session 的 ID"
        end
      ensure
        client.close
      end
      db = SQLite3::Database.new(store, readonly: true)
      assert_equal 0, db.get_first_value("SELECT COUNT(*) FROM memory_rows")
      assert_equal 0, db.get_first_value("SELECT COUNT(*) FROM closeouts")
      db.close
      refute Dir.exist?(File.join(dir, "evidence")), "拒絕 capture 不得產生 snapshot"
      # 模擬明確 --resume <原 ID> 的已定案原生 env；不是 Host 機制重測。
      recovered = Support::MCPClient.new(store, home: home, host: "Claude Code", cwd: dir,
        state_dir: state, session_id: original)
      begin
        assert_equal [], recovered.read
      ensure
        recovered.close
      end
    end
  end

  def test_hook_supplies_original_resume_command_without_review_receipt
    Dir.mktmpdir("omos-g6-original-id-") do |dir|
      home = File.join(dir, "home")
      FileUtils.mkdir_p(home)
      %w[startup resume].each do |source|
        sid = "original-#{source}"
        output, error, status = Support.run_session_start(host: "Claude Code", session_id: sid,
          source: source, cwd: dir, state_dir: File.join(dir, "state"), home: home)
        assert status.success?, error
        context = JSON.parse(output).dig("hookSpecificOutput", "additionalContext")
        command = context[/接續指令：(.+)$/, 1]
        refute_nil command, "沒有待回顧時也必須提供原對話的恢復指令"
        assert_equal ["claude", "--resume", sid], Shellwords.split(command)
      end
      output, error, status = Support.run_session_start(host: "Codex", session_id: "codex-resume",
        source: "resume", cwd: dir, state_dir: File.join(dir, "state"), home: home)
      assert status.success?, error
      refute_includes output, "claude --resume"
    end
  end

  def test_non_claude_and_missing_native_id_do_not_receive_continue_diagnosis
    Dir.mktmpdir("omos-g6-other-errors-") do |dir|
      home = Support::FakeHome.seed_install_receipt(File.join(dir, "home"))
      ["Codex", "Claude Code"].each do |host|
        client = Support::MCPClient.new(File.join(dir, "personal.db"), home: home, host: host,
          cwd: dir, state_dir: File.join(dir, "state"), session_id: "")
        begin
          if host == "Codex"
            client.call_tool("personal_memory_bind_session", {}, meta: { "threadId" => "absent-codex-session" })
          end
          response = client.read
          assert_equal "REFUSED", response.fetch("status")
          expected = host == "Codex" ? "MCP_NO_SESSION_RECORD" : "MCP_NATIVE_SESSION_ID_UNAVAILABLE"
          assert_equal expected, response.fetch("code")
          refute_includes response.fetch("detail"), "claude --resume"
        ensure
          client.close
        end
      end
    end
  end

  def test_installed_hook_supplies_executable_cli_without_path_dependency
    Dir.mktmpdir("omos-g6-entry-") do |dir|
      home = File.join(dir, "home with spaces")
      Support::FakeHome.seed(home)
      inst = OMOS::Installer.new(home: home)
      inst.install
      receipt = JSON.parse(File.read(inst.receipt_path))
      receipt["weekly_review_origin_at"] = (Time.now - 21 * 86_400).utc.iso8601
      File.write(inst.receipt_path, JSON.generate(receipt))
      hook = inst.hook_command
      out, err, status = Open3.capture3({"HOME" => home, "OMOS_SESSION_STATE_DIR" => File.join(dir, "state")},
        hook, "--host", "Claude Code", "--runtime-scope-mode", "EMPLOYEE_PRIVATE",
        stdin_data: JSON.generate(session_id: "g6-cli-path", cwd: dir, source: "startup"))
      assert status.success?, err
      context = JSON.parse(out).dig("hookSpecificOutput", "additionalContext")
      encoded = context[/回顧 CLI（JSON 路徑）：(.+)$/, 1]
      refute_nil encoded, "啟動提示缺同版本 CLI 路徑"
      cli = JSON.parse(encoded)
      command = context[/接續指令：(.+)$/, 1]
      refute_nil command
      assert_equal ["claude", "--resume", "g6-cli-path"], Shellwords.split(command)
      assert File.executable?(cli)
      assert_equal File.realpath(File.join(home, ".omos/personal-memory/current/exe/omos-personal-memory")), File.realpath(cli)
      usage, usage_err, usage_status = Open3.capture3({"HOME" => home, "PATH" => "/usr/bin:/bin"}, cli, "help")
      assert usage_status.success?, usage_err
      assert_includes usage, "--interview"
    end
  end

  def test_skill_uses_given_absolute_cli_for_all_review_commands
    skill = File.read(File.expand_path("../skills/weekly-review/SKILL.md", __dir__))
    assert_includes skill, "回顧 CLI（JSON 路徑）"
    refute_match(/^omos-personal-memory review /, skill)
    assert_includes skill, "不能只在原字串外包雙引號"
    %w[due history done].each { |operation| assert_includes skill, "<回顧CLI安全shell單詞> review #{operation}" }
  end

  def test_documented_shell_word_handles_both_quote_kinds
    Dir.mktmpdir("omos-g6-quoted-cli-") do |dir|
      home = File.join(dir, "home with \"double\" and 'single'")
      Support::FakeHome.seed(home)
      OMOS::Installer.new(home: home).install
      cli = File.join(home, ".omos/personal-memory/current/exe/omos-personal-memory")
      # 與文件相同的 POSIX 單引號 recipe；不是只在路徑兩側加雙引號。
      word = "'" + cli.gsub("'", %q('"'"')) + "'"
      output, error, status = Open3.capture3({"HOME" => home}, "/bin/sh", "-c", "#{word} help")
      assert status.success?, error
      assert_includes output, "--interview"
    end
  end
end
