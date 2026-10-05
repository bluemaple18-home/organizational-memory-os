# frozen_string_literal: true

# **每一個對外表面都必須被端到端呼叫過。**
#
# ## 為什麼有這一支（Hard Stop 的產物）
#
# 同一個根因在這個 session 裡出現了三次：
#
#   repair-01 P1-1  guard 有定義卻從未被呼叫，而測試只打 Contract.resource_problem
#   repair-01 P1-3  ReviewQueue 依賴被「測試先 require」遮住
#   召回    P1-1  RecallTool 從來沒有被呼叫過，只斷言它出現在 tools/list
#
# 三次的修法都是同一形狀：「讓那一條測試改走正式入口」。第三次之後不該再補
# 第四個同形狀的修法——該一次定義完整：**對外表面的清單是已知的，所以
# 「每一個都被真的呼叫過」可以用枚舉來保證，而不是靠人記得。**
#
# ## 它保證什麼、不保證什麼
#
# 保證：每個 MCP 工具都有測試真的發過 `tools/call`；每個 CLI 子命令都有測試
# 真的執行過。所以「工具存在但參數讀錯」這類缺陷不可能再全綠通過。
#
# **不保證**行為正確——那是各自的測試要做的事。這支只保證**沒有未被觸碰的
# 表面**。新增一個工具或子命令而沒有端到端測試時，它會轉紅。

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "minitest/autorun"
require "omos/mcp_server"
require "omos/cli"

class SurfaceCoverageTest < Minitest::Test
  TEST_DIR = __dir__

  # 所有測試檔的內容（含 conformance），一次讀進來。
  # **空白正規化後**才比對：真實的呼叫經常跨行
  #   client.call_tool(
  #     "personal_memory_accept",
  #     { ... })
  # 不正規化就會漏掉它們，而「漏掉」在這支裡等於假綠燈。
  def all_test_sources
    @all_test_sources ||= Dir.glob(File.join(TEST_DIR, "**", "*.rb"))
                             .reject { |f| f.end_with?("surface_coverage.rb") }
                             .map { |f| [File.basename(f), File.read(f).gsub(/\s+/, " ")] }
  end

  # MCP 工具：Codex 專屬的 bind tool 也要算進來。
  def mcp_tool_names
    (OMOS::MCPServer::TOOLS + [OMOS::MCPServer::BindSessionTool])
      .map { |t| t.name_value }.uniq
  end

  # CLI 子命令：從 dispatch 的 `when "x"` 枚舉，不是手列。
  def cli_subcommands
    src = File.read(File.expand_path("../lib/omos/cli.rb", __dir__))
    dispatch = src[/def run\b.*?\n    end\n/m] || src
    dispatch.scan(/when "([a-z-]+)"\s+then cmd_/).flatten.uniq
  end

  # MCP 工具：**全部**都必須被真的呼叫過。只有九支，沒有欠債的空間。
  def test_every_mcp_tool_is_actually_invoked_by_some_test
    uncovered = mcp_tool_names.reject do |name|
      all_test_sources.any? do |_file, src|
        src.match?(/call_tool\(\s*"#{Regexp.escape(name)}"/) ||
          src.match?(/"name"\s*=>\s*"#{Regexp.escape(name)}"/)
      end
    end

    assert_empty uncovered,
                 "這些 MCP 工具沒有任何測試真的呼叫過它（只出現在 tools/list 不算）：" \
                 "#{uncovered.inspect}"
  end

  # CLI 子命令：**欠債明列，只能縮不能長。**
  #
  # 這六個是本卡之前就沒有端到端測試的既有缺口。把它們寫出來而不是放寬條件，
  # 理由有兩個：
  #   ① 新增的表面（promote／recall）仍然會被強制覆蓋——那是這條規則的用途
  #   ② 欠債是可見的；要還的時候從這個清單刪一行，而不是去猜哪些沒測
  #
  # **清單變長就是轉紅。** 不得為了讓測試過而往裡面加東西。
  # 經實測確認這六個沒有任何測試真的執行過它們（不是偵測誤判——我用
  # 正規化後的全文掃過 run_cli／CLI.run／Open3／exe 路徑的呼叫跡象，皆為 0）。
  CLI_COVERAGE_DEBT = %w[write journal schedule closeout uninstall rollback].freeze

  def cli_covered?(name)
    all_test_sources.any? do |_file, src|
      # 精確形式：子命令以字串引數出現在真的執行裡（Open3／CLI.run／exe）。
      n = Regexp.escape(name)
      # 必須是**真的執行**裡的引數，不是隨便提到名字。
      src.match?(/run_cli\(\s*"#{n}"/) ||
        src.match?(/CLI\.run\(\[\s*"#{n}"/) ||
        src.match?(/omos-personal-memory"\)?,?\s*"#{n}"/) ||
        src.match?(/"#{n}",\s*"--store"/) ||
        src.match?(/"#{n}",\s*"--home"/) ||
        src.match?(/EXE,\s*"#{n}"/)
    end
  end

  def test_every_cli_subcommand_is_covered_or_declared_as_debt
    subs = cli_subcommands
    refute_empty subs, "沒有枚舉到任何 CLI 子命令——枚舉本身壞了"

    uncovered = subs.reject { |n| cli_covered?(n) }
    news = uncovered - CLI_COVERAGE_DEBT
    assert_empty news,
                 "這些 CLI 子命令沒有端到端測試，而且不在已宣告的欠債清單裡：#{news.inspect}"

    # 欠債清單不得包含已經有測試的項目——否則它會慢慢變成「放寬條件的地方」。
    stale_debt = CLI_COVERAGE_DEBT.select { |n| cli_covered?(n) }
    assert_empty stale_debt,
                 "這些已經有測試了，請從 CLI_COVERAGE_DEBT 移除：#{stale_debt.inspect}"
  end

  # 枚舉本身要承重：如果 TOOLS 讀不到或 dispatch 掃不到，前兩條會變成空檢查。
  def test_the_enumeration_itself_is_load_bearing
    assert_operator mcp_tool_names.size, :>=, 8, "MCP 工具枚舉異常"
    assert_operator cli_subcommands.size, :>=, 10, "CLI 子命令枚舉異常"
  end
end
