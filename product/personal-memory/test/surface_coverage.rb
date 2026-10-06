# frozen_string_literal: true

# **每一個對外表面都必須被真的執行過——用執行紀錄證明，不是掃原始碼。**
#
# ## 為什麼有這一支（Hard Stop 的產物）
#
# 同一個根因在這個 session 裡出現了三次：
#
#   repair-01 P1-1  guard 有定義卻從未被呼叫，而測試只打 Contract.resource_problem
#   repair-01 P1-3  ReviewQueue 依賴被「測試先 require」遮住
#   召回    P1-1  RecallTool 從來沒被呼叫過，只斷言它出現在 tools/list
#
# 三次的修法都是同一形狀（讓那一條測試改走正式入口），所以改成一次定義完整：
# 對外表面的清單是已知的，「每一個都被真的執行過」可以用枚舉保證。
#
# ## 第一版錯在哪（review 第 2 輪的 P2）
#
# 第一版是**掃測試原始碼的正規式**，所以一行註解
#
#   # client.call_tool("personal_memory_recall", {})
#
# 就算覆蓋。reviewer 實測 `comment_only_matches: true`，並正確指出那只能叫
# source inventory／lint，不能宣稱「真的被呼叫過」。
#
# **我立這支斷言正是為了防「宣稱的事沒被證明」，結果它自己就犯了同一條。**
#
# 現在的做法：`Support.record_surface` 在**執行期**把真的被呼叫的表面寫進
# `OMOS_SURFACE_LOG`；這支斷言去跑那些測試、再讀那份紀錄。
# **註解寫不出紀錄。**

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "minitest/autorun"
require "open3"
require "tmpdir"
require "rbconfig"
require "omos/mcp_server"
require "omos/cli"

class SurfaceCoverageTest < Minitest::Test
  # 提供那些呼叫的測試檔。3b 走的是 `Support::MCPClient`，所以它的工具呼叫
  # 也會被記錄——五支既有工具與 Codex 的 bind tool 是它在測的。
  # 3b 走 Support::MCPClient（五支既有工具 ＋ Codex 的 bind tool）；
  # 3c 是唯一透過 MCP 關帳的 suite，所以 personal_memory_closeout 要靠它。
  # 這支因此跑得慢（約兩分鐘）——那是「用執行證明而不是掃原始碼」的代價。
  SUITES = %w[mcp_tool_calls.rb conformance_3b.rb conformance_3c.rb].freeze

  # CLI 子命令分**兩類**，不能混為一談：
  #
  # ① 真的沒有端到端測試——欠債，**只能縮不能長**
  # ② 別的 suite（3a／3c）確實執行過，但那些 suite 直接用 Open3 叫 exe、
  #    沒有經過會記錄的 helper，所以**這個機制觀測不到**
  #
  # 把兩類分開寫是因為它們要做的事不同：① 要補測試，② 要把那些 suite 改走
  # 記錄 helper。混成一個清單會讓「已經測過」和「沒測過」看起來一樣。
  CLI_COVERAGE_DEBT = %w[write journal schedule closeout uninstall rollback].freeze

  # 實測確認這幾支在 3a／3c 裡真的被執行（Open3 叫 exe），只是觀測不到。
  CLI_COVERED_ELSEWHERE = %w[status review install setup doctor].freeze

  # 執行紀錄只有一條來源：**這支斷言自己 spawn、自己收**。
  #
  # ## 為什麼不接受外部紀錄（repair-02 的做法，已撤銷）
  #
  # repair-02 我加了一條「外部已給非空紀錄檔就直接讀」的快路徑，理由是省時間。
  # reviewer 手寫 15 行 TSV、一個測試都沒跑，這支仍然 5/5 全綠——
  # 因為它不驗本輪的 run identity、不驗 commit SHA、不驗 suite 有沒有真的啟動
  # 並正常結束，也不知道那是不是上一輪的舊檔。
  #
  # **那條快路徑是我自己發明的，而且沒有人要我省那八分鐘。** 它把這支從
  # 「執行證明」降級成「願意相信的快取」，正是這支存在的理由的反面。
  #
  # 要讓外部紀錄可信，需要 run-scoped receipt：本輪隨機 run ID ＋ target SHA ＋
  # 每支 suite 的 START/COMPLETED_SUCCESS ＋ 開始前截空。但那個 run ID 必須由
  # **本輪的 gate** 產生，外部 runner 無法預知——所以它終究得由 gate 啟動，
  # 繞回同一件事。於是最小且誠實的做法就是：**永遠自己 spawn。**
  #
  # 代價是這支要跑約八分鐘（整個跑 3b／3c）。那是真實執行證明的價格。
  def executed_surfaces
    @executed_surfaces ||= Dir.mktmpdir do |dir|
      log = File.join(dir, "surfaces.tsv")
      # 每一輪都從空白開始，所以舊檔不可能造成假綠。
      File.write(log, "")
      SUITES.each do |suite|
        path = File.expand_path(suite, __dir__)
        env = { "OMOS_SURFACE_LOG" => log,
                "BUNDLE_GEMFILE" => File.expand_path("../Gemfile", __dir__) }
        out, st = Open3.capture2e(env, RbConfig.ruby, path)
        # suite 沒有正常結束就不得據以判斷覆蓋——半套的紀錄比沒有更糟。
        raise "#{suite} 沒有通過，無法據以判斷覆蓋：\n#{out[-1200..] || out}" unless st.success?
      end
      parse_log(File.readlines(log))
    end
  end

  def parse_log(lines)
    lines.map(&:strip).reject(&:empty?)
         .map { |l| l.split("\t", 2) }
         .each_with_object({ "mcp_tool" => [], "cli_subcommand" => [] }) do |(kind, name), acc|
           (acc[kind] ||= []) << name
         end
         .transform_values(&:uniq)
  end

  def mcp_tool_names
    (OMOS::MCPServer::TOOLS + [OMOS::MCPServer::BindSessionTool])
      .map { |t| t.name_value }.uniq
  end

  # CLI 子命令從 dispatch 枚舉，不是手列。
  def cli_subcommands
    src = File.read(File.expand_path("../lib/omos/cli.rb", __dir__))
    dispatch = src[/def run\b.*?\n    end\n/m] || src
    dispatch.scan(/when "([a-z-]+)"\s+then cmd_/).flatten.uniq
  end

  def test_the_recording_mechanism_itself_works
    # 若紀錄壞了，下面兩條會變成空檢查而全綠——所以先證明它有在記。
    refute_empty executed_surfaces["mcp_tool"], "執行紀錄裡一筆 MCP 呼叫都沒有"
    refute_empty executed_surfaces["cli_subcommand"], "執行紀錄裡一筆 CLI 執行都沒有"
  end

  def test_a_comment_cannot_count_as_coverage
    # 直接證明第一版的缺陷不會再成立：紀錄只有執行才寫得出來。
    # 這一行本身就是 reviewer 用來打破第一版的那個反例。
    #   client.call_tool("personal_memory_nonexistent_tool", {})
    refute_includes executed_surfaces["mcp_tool"], "personal_memory_nonexistent_tool",
                    "註解不得產生執行紀錄"
  end

  def test_every_mcp_tool_is_actually_executed
    uncovered = mcp_tool_names - executed_surfaces["mcp_tool"]
    assert_empty uncovered,
                 "這些 MCP 工具沒有被任何測試**真的呼叫**過：#{uncovered.inspect}"
  end

  def test_every_cli_subcommand_is_executed_or_declared_as_debt
    subs = cli_subcommands
    refute_empty subs, "沒有枚舉到任何 CLI 子命令——枚舉本身壞了"

    executed = executed_surfaces["cli_subcommand"]
    uncovered = subs - executed
    news = uncovered - CLI_COVERAGE_DEBT - CLI_COVERED_ELSEWHERE
    assert_empty news,
                 "這些 CLI 子命令沒有被真的執行過，而且不在任何已宣告的清單裡：#{news.inspect}"

    # 兩個清單都不得包含已經被觀測到的項目——否則它們會慢慢變成放寬條件的地方。
    stale = (CLI_COVERAGE_DEBT + CLI_COVERED_ELSEWHERE) & executed
    assert_empty stale,
                 "這些已經被這個機制觀測到了，請從清單移除：#{stale.inspect}"
  end

  # **外部紀錄不得影響結果。** repair-02 的快路徑就是這樣被偽造的：
  # 手寫 15 行 TSV、一個測試都沒跑，全綠。
  def test_an_external_log_cannot_influence_the_verdict
    src = File.read(__FILE__)
    # 整支裡只有 spawn 時會寫這個環境變數，不得有任何「讀外部值」的路徑。
    reads = src.scan(/ENV\["OMOS_SURFACE_LOG"\]/).size
    assert_equal 0, reads,
                 "這支不得讀 OMOS_SURFACE_LOG 的外部值——那條路可被手寫 TSV 偽造"
    assert_includes src, "File.write(log, \"\")",
                    "每一輪必須從空白紀錄開始，否則舊檔會造成假綠"
  end

  def test_the_enumeration_itself_is_load_bearing
    assert_operator mcp_tool_names.size, :>=, 13, "MCP 工具枚舉異常"
    assert_operator cli_subcommands.size, :>=, 10, "CLI 子命令枚舉異常"
  end
end
