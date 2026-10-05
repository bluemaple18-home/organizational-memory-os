# frozen_string_literal: true

# 上游正式驗證鏈。
#
# **為什麼要獨立一個檔**：2026-10-02 的 review 抓到我改了
# `runtime_log_oracle` 卻沒接上 `validate_personal_memory_runtime_contract.rb`
# ——新錯碼沒進 ERROR_CONTRACT、`rejected_path` 沒進 REQUIRED_BINDING_KEYS
# 與 BINDINGS。**產品 conformance 全綠，上游契約鏈卻是紅的，而我連那條鏈都
# 沒跑過。**
#
# 把它納入 conformance。**措辭要準確**：這保證的是「**執行這一支時**不會漏掉
# 上游鏈」，**不是**技術上保證任何人都不可能忘記執行它（2026-10-02 review 的
# 措辭更正）。要做到後者需要另一套 runner，而那不值得。
#
# 不放進 3a／3c 的理由：這些 validator 會開自己的 store，塞進那些檔案的行程
# 裡會跟測試開著的連線互相干擾（實測會讓 3a 在重開連線時炸在
# `PRAGMA journal_mode=WAL`）。

require "open3"
require "tmpdir"
require "rbconfig"
require_relative "support"

C = Support::Checks.new("upstream")
C.group = "U"

REPO_ROOT = File.expand_path("../../..", __dir__)
GEMFILE = File.expand_path("../Gemfile", __dir__)

# 這兩支是**治理面的 gate**：
#   runtime contract —— evaluator 會回的錯碼必須全部在 error_contract 宣告過，
#                        path 與 binding 鍵必須與 spec 一致
#   governance drift —— package 內的治理檔必須與 repo 原件逐位元組相同
SCRIPTS = %w[
  validate_personal_memory_runtime_contract.rb
  validate_packaged_governance_drift.rb
  validate_recall_context_pack_contract.rb
].freeze

SCRIPTS.each do |script|
  path = File.join(REPO_ROOT, "scripts", script)
  out, st = Dir.mktmpdir("omos-upstream") do |vdir|
    env = ENV.to_h.merge("HOME" => vdir, "BUNDLE_GEMFILE" => GEMFILE)
    env["RUBYOPT"] = nil
    env["RUBYLIB"] = nil
    Open3.capture2e(env, RbConfig.ruby, path, chdir: REPO_ROOT)
  end
  C.check("#{script} 必須 PASS",
          "exit=#{st.exitstatus}｜#{out.lines.grep(/^(PASS|FAIL)/).first.to_s.strip[0, 70]}",
          st.exitstatus.zero? && out.match?(/^PASS/))
end

# 兩份治理原件必須逐位元組相同——drift gate 之外再直接比一次，
# 因為「忘了 git add 原件」是實際發生過的錯（2026-10-02）。
%w[scripts/lib/runtime_log_oracle.rb 規格/v0.1/personal-harness-integration.yaml].each do |rel|
  origin = File.join(REPO_ROOT, rel)
  packaged = File.expand_path("../governance/#{rel}", __dir__)
  same = File.file?(origin) && File.file?(packaged) &&
         File.binread(origin) == File.binread(packaged)
  C.check("原件與 package 內的 #{File.basename(rel)} 逐位元組相同", same.to_s, same)
end

C.report!
