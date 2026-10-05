# frozen_string_literal: true
#
# SessionStart hook 入口。
#
# **吃的是真 Host 的 stdin**（review P1-B）：兩個 Host 都送
#   { session_id, cwd, hook_event_name, source, ... }
# 本專案自訂的 host / runtime_scope_mode 不在其中，因此由 installer 寫進
# 註冊時的命令列參數（設定檔即信任邊界，hook 沒有 env 欄位可用）。
#
# 輸出的 binding 只是給模型看的 context；**真正被信任的是落地的 session 記錄**，
# 由 MCP server 自己讀回（見 lib/omos/session_state.rb）。

# artifact 必須用**自己的** Gemfile 與 vendored gem，不得繼承呼叫端的 bundler
# 環境。原本寫 ||=，於是從任何 bundler 專案目錄（或被這類行程 spawn）執行時，
# 繼承來的 BUNDLE_GEMFILE 會讓 artifact 去載別人的 gem——實測已安裝的 artifact
# 因此載到 repo 的 vendor 而非自己的。一律強制覆寫並清掉繼承的 bundler 狀態。
ENV["BUNDLE_GEMFILE"] = File.expand_path("../../../Gemfile", __dir__)
%w[RUBYOPT BUNDLE_PATH BUNDLE_BIN_PATH BUNDLE_APP_CONFIG BUNDLER_VERSION
   BUNDLER_SETUP].each { |k| ENV.delete(k) }
require "bundler/setup"
$LOAD_PATH.unshift(File.expand_path("../..", __dir__))
require "omos/version_guard"
OMOS::VersionGuard.assert!
require "omos/runtime_profile"
OMOS::RuntimeProfile.assert_supported!
require "omos/session_start"
require "omos/session_state"
require "omos/installer"
require "omos/review_ledger"
require "json"
require "optparse"
require "shellwords"

opts = { host: ENV["OMOS_HOST"], scope_mode: ENV["OMOS_RUNTIME_SCOPE_MODE"] }
OptionParser.new do |o|
  o.on("--host HOST") { |v| opts[:host] = v }
  o.on("--runtime-scope-mode MODE") { |v| opts[:scope_mode] = v }
end.parse!(ARGV)

raw = $stdin.tty? ? "" : $stdin.read.to_s
payload = raw.strip.empty? ? {} : (JSON.parse(raw) rescue {})

session_id = payload["session_id"]
cwd = payload["cwd"] || Dir.pwd
source = payload["source"]

if opts[:host].nil? || opts[:scope_mode].nil?
  warn "REFUSED MISSING_TRUSTED_AUTHORITY_INPUT（installer 應以命令列參數提供 --host 與 --runtime-scope-mode）"
  exit 1
end
if session_id.nil? || session_id.to_s.strip.empty?
  warn "REFUSED MISSING_HOST_SESSION_ID（stdin 未提供 session_id；hook_event_name=#{payload["hook_event_name"].inspect}）"
  exit 1
end

begin
  binding_out = OMOS::SessionStart.produce(
    host: opts[:host],
    native_session_id: session_id,
    cwd: cwd,
    project_ref: OMOS::SessionStart.project_ref_for(cwd),
    runtime_scope_mode: opts[:scope_mode]
  )
rescue OMOS::SessionStart::Refused => e
  warn "REFUSED #{e.code}"
  exit 1
end

# 落地可信事實，供 MCP server 讀回；模型不經手。
OMOS::SessionState.record!(host: opts[:host], session_id: session_id, cwd: cwd, source: source)

# 待辦提示（CARD-WEEKLY-REVIEW-INTERVIEW-20261001）。
#
# 只帶**週次與筆數**，不帶任何知識內容——與 review receipt 同一條界線。
# 沒有欠著的週期就完全不提。
#
# **這是 best-effort，不得讓 binding 失敗**：session 綁定是這支 hook 的本職，
# 提示只是附加。store 沒建立、被鎖住、receipt 讀不到，一律當成「沒有待辦」，
# 不讓一個提示把使用者的 session 弄不起來。
def omos_pending_note
  receipt = File.expand_path(OMOS::Installer::RECEIPT_PATH)
  return nil unless File.file?(receipt)

  origin = JSON.parse(File.read(receipt))["weekly_review_origin_at"]
  return nil if origin.nil?

  store = File.expand_path(OMOS::Installer::DEFAULT_STORE)
  return nil unless File.file?(store)

  runtime = OMOS::Runtime.open(store)
  out = OMOS::ReviewLedger.outstanding(runtime, origin,
                                       surface: OMOS::Runtime::SURFACES[:cli])
  return nil if out.nil?

  parts = []
  if out[:current_is_missing]
    parts << "本週（#{out[:current_period]}）的回顧尚未完成，#{out[:current_due_count]} 筆待處理"
  end
  parts << "另有 #{out[:overdue_periods].join("、")} 未補" unless out[:overdue_periods].empty?
  return nil if parts.empty?

  note = "#{parts.join("；")}。使用者沒有主動提起時，請先問他要不要現在做這週的回顧。"
  # 原生註冊由 Installer 負責；context 仍提供同版本方法與 CLI 的精確路徑。
  # JSON 編碼避免安裝路徑的引號／控制字元破壞提示，不依賴 shell PATH。
  skill = File.join(OMOS::Contract::ARTIFACT_ROOT, "skills/weekly-review/SKILL.md")
  if File.file?(skill)
    note += "\n使用者同意開始後，先讀取下列方法文件，再讀實際待辦並提問；問完停下等回答。"
    note += "\n回顧方法文件（JSON 路徑）：#{JSON.generate(skill)}"
    cli = File.join(OMOS::Contract::ARTIFACT_ROOT, "exe/omos-personal-memory")
    if File.executable?(cli)
      note += "\n回顧 CLI（JSON 路徑）：#{JSON.generate(cli)}"
    else
      note += "\n回顧 CLI 缺失：請回報安裝不完整，不要猜測其他版本的入口。"
    end
  else
    note += "\n回顧方法文件缺失：請回報安裝不完整，不要宣告已完成回顧。"
  end
  note
rescue StandardError
  nil
end

context = "omos-personal-memory 已綁定此 session（effective_scope=" \
          "#{binding_out["effective_scope"]}）。寫入一律經 Runtime 治理層。"
if opts[:host] == "Claude Code"
  # 只呈現 Host payload 的原對話 ID；這不是 MCP authority 傳遞，也不改查找鍵。
  context += "\nClaude Code 接續支援：請使用明確 --resume <原 ID>，目前不支援 -c／--continue。" \
             "此 hook 記錄不代表 MCP 綁定已成功；若 MCP 拒絕，停止操作並把下列指令交給使用者，" \
             "不要自行啟動另一個 Claude 或改走 CLI。請在原專案目錄執行。"
  context += "\n接續指令：#{Shellwords.join(["claude", "--resume", session_id])}"
end
note = omos_pending_note
context = "#{context}\n#{note}" unless note.nil?

puts JSON.generate({ "hookSpecificOutput" => {
                       "hookEventName" => payload["hook_event_name"] || "SessionStart",
                       "additionalContext" => context
                     } })
