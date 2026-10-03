# frozen_string_literal: true
# G6 一次性沙箱探測；只造假資料，不操作正式 HOME 或正式週期。
require "json"
require "tmpdir"
require "fileutils"
require "open3"
require "timeout"
require_relative "/Users/matt/Documents/ChatGPT/知識庫-emem-b/product/personal-memory/test/support"
require "omos/installer"
require "omos/inbox"
require "omos/review_ledger"

dir = Dir.mktmpdir("emos-g6-")
home = File.join(dir, "home")
Support::FakeHome.seed(home)
store = File.join(home, ".omos/personal-memory/personal.db")
installed = OMOS::Installer.new(home: home, store_path: store,
  personal_identity: { "employee_owner_ref" => Support::Fixtures::EMP, "tenant_id" => Support::Fixtures::TENANT })
installed.install
rt = OMOS::Runtime.open(store)
anchor = Time.parse(OMOS::ReviewQueue.period_for(Time.now)[:scheduled_anchor_at])
note = File.join(dir, "synthetic.md")
File.write(note, "G6 合成測試：每週回顧應先問使用者，等待回答。")
OMOS::Inbox.import(rt, store, note, memory_kind: "DECISION",
  owner_ref: Support::Fixtures::EMP, tenant_id: Support::Fixtures::TENANT, now: anchor - 3600)
rt.store.close
receipt = JSON.parse(File.read(installed.receipt_path))
receipt["weekly_review_origin_at"] = (Time.now - 21 * 86400).utc.iso8601
File.write(installed.receipt_path, JSON.pretty_generate(receipt))
out, err, status = Support.run_session_start(host: "Claude Code", session_id: "g6-probe",
  cwd: dir, home: home, state_dir: File.join(dir, "state"))
context = JSON.parse(out).dig("hookSpecificOutput", "additionalContext")
skill = File.join(home, ".omos/personal-memory/current/skills/weekly-review/SKILL.md")
puts JSON.generate({ fixture: dir, home: home, hook_exit: status.exitstatus,
  hook_context: context, installed_skill_exists: File.file?(skill),
  hook_mentions_skill: context.include?("SKILL.md"), hook_error: err })
puts "HOST_PROBE_NOT_RUN"
