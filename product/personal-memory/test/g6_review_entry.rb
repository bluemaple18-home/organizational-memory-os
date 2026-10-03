# frozen_string_literal: true
# 只在合成 HOME 驗證方法與 CLI 同一版本；不是模型遵從性證明。
require "minitest/autorun"
require "tmpdir"
require "json"
require "open3"
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "omos/installer"
require "omos/inbox"
require_relative "support"

class G6ReviewEntryTest < Minitest::Test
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
