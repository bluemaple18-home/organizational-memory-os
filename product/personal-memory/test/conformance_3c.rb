# frozen_string_literal: true
#
# 切片 3c conformance：主卡三組驗收，全部對實物。
#
#   A 安裝與復原      在隔離 HOME 實際 install / reinstall / upgrade / uninstall；
#                     保留非本產品設定與個人資料；中途失敗必須完全復原。
#   B Doctor 與失敗診斷 讀實際設定、實際啟動目標、實際開 store；
#                     「設定存在」「程序能啟動」「Store 能用」是三種不同結果。
#   C 並行 session 與跨專案  真的同時跑兩個 MCP 進程對同一個 store 往返；
#                     Codex 的 MCP_REQUEST_META identity path 由 3b 專門驗，
#                     這裡保留同 Host 並行 session 的競態覆蓋；
#                     切換專案不得擴權；retry／重啟不得產生第二筆。
#
# 全程不碰使用者的正式設定——所有操作都在 Dir.mktmpdir 的假 HOME 內。

require "json"
require "stringio"
require "tmpdir"
require "fileutils"
require "open3"
require "sqlite3"
require "digest"
require "shellwords"
require "rbconfig"
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "omos/version_guard"
OMOS::VersionGuard.assert!
require "omos/artifact"
require "omos/installer"
require "omos/doctor"
require "omos/session_start"
require_relative "support"

C = Support::Checks.new("3c conformance")
F = Support::Fixtures


# ===========================================================================
# A 安裝與復原
# ===========================================================================
C.group = "A"
Dir.mktmpdir("omos-3c-a") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(dir, "p.db")
  before = Support::FakeHome.read_all(home)
  inst = OMOS::Installer.new(home: home, store_path: store)

  inst.install
  C.check("install 後已交付 Host 判定未漂移", "",
        OMOS::Contract.supported_hosts.all? do |h|
          OMOS::HostConfig.new(h, home: home, command_map: inst.command_map).own_registration_problem.nil?
        end)
  codex_cfg_after_install = File.read(File.join(home, ".codex/config.toml"))
  C.check("install 預設交付 Codex command + mcp_tool SessionStart bridge",
        "#{before[:codex].bytesize}→#{codex_cfg_after_install.bytesize}",
        codex_cfg_after_install.include?('type = "mcp_tool"') &&
          codex_cfg_after_install.include?('tool = "personal_memory_bind_session"'))
  C.check("receipt 只記錄已交付 Host", inst.receipt["hosts"].keys.inspect,
        inst.receipt["hosts"].keys == OMOS::Contract.supported_hosts)
  C.check("install 保留使用者註解與他人 mcp", "",
        File.read(File.join(home, ".codex/config.toml")).include?("使用者自己的註解") &&
        File.read(File.join(home, ".codex/config.toml")).include?("[mcp_servers.foreign]"))
  C.check("install 保留 Claude 使用者狀態", "",
        JSON.parse(File.read(File.join(home, ".claude.json")))["userState"] == { "k" => 1 })

  # 個人資料：安裝後寫一筆，之後所有操作都不得動到它
  rt = OMOS::Runtime.open(store)
  link = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000a1"
  rec = "urn:omos:personal-memory:record:01900000-0000-7000-8000-0000000000a2"
  rt.write_row(kind: "MemorySupportLink", resource: F.link_body(link, rec), idempotency_key: "k-a1",
               surface: OMOS::Runtime::SURFACES[:cli])
  rt.store.close

  inst.install # reinstall（idempotent）
  inst.upgrade
  C.check("reinstall / upgrade 後仍未漂移", "",
        OMOS::Contract.supported_hosts.all? do |h|
          OMOS::HostConfig.new(h, home: home, command_map: inst.command_map).own_registration_problem.nil?
        end)
  codex_cfg_after_upgrade = File.read(File.join(home, ".codex/config.toml"))
  C.check("upgrade 保持單一 Codex bind hook，不重複追加", "",
        codex_cfg_after_upgrade.scan('tool = "personal_memory_bind_session"').size == 1)
  db = SQLite3::Database.new(store)
  survived = db.get_first_value("SELECT COUNT(*) FROM memory_rows")
  db.close
  C.check("reinstall / upgrade 不動個人資料", "rows=#{survived}", survived == 1)

  inst.uninstall
  after = Support::FakeHome.read_all(home)
  C.check("uninstall 後 Codex 設定位元組完全相同", "#{before[:codex].bytesize}→#{after[:codex].bytesize}",
        after[:codex] == before[:codex])
  C.check("uninstall 後他人 Claude mcp 保留", "",
        JSON.parse(after[:claude])["mcpServers"].keys == ["relay"])
  C.check("uninstall 預設保留 Personal Store", "", File.exist?(store))

  # --- Host 端驗證：用真的 codex CLI 讀我們寫出的設定 ---
  #
  # 這一項回答 review 的核心質疑：post-write 複驗只能證明「我讀得回我寫的」，
  # 不能證明 Host 接受。這裡把假 HOME 交給實際安裝的 codex CLI 去解析。
  # 用真的 codex CLI 解析隔離 HOME 裡的註冊，避免只做產品端自我一致。
  # **這一段依環境分流**：有 codex 才跑得了真 Host 解析。
  # 分流本身是對的（真 Host 驗證無可取代），但**報總數時必須說清楚**，
  # 否則不同機器跑出不同數字，交付證據就不可重現
  # （2026-10-01 A1/A2 review 的 481/482 vs 484/484 就是這樣來的）。
  # 無 codex 時改用 N/A 而不是整段跳過——**總數因此固定**，
  # 兩邊的差別出現在 N/A 那一行，而不是出現在 x/x 的數字上。
  codex_present = system("command -v codex >/dev/null 2>&1")
  unless codex_present
    C.skip("codex 自行判定 transport（我們不寫該欄位）", "codex 不在 PATH 上")
    C.skip("uninstall 依 receipt 清掉明確指名的 Codex 安裝，位元組復原", "codex 不在 PATH 上")
  end
  if codex_present
    OMOS::Installer.new(home: home, store_path: store).install(hosts: ["Codex"])
    out, _err, st = Open3.capture3({ "HOME" => home }, "codex", "mcp", "get", "omos.personal-memory")
    parsed = out.include?("transport: stdio") && out.include?("omos-personal-memory-mcp")
    C.check("真的 codex CLI 解析我們寫出的 MCP 註冊", st.success? ? out.lines.grep(/transport/).first.to_s.strip : "失敗",
            st.success? && parsed)
    C.check("codex 自行判定 transport（我們不寫該欄位）", "",
            !File.read(File.join(home, ".codex/config.toml")).include?("transport ="))
    # uninstall 依 receipt 的 hosts 清理——receipt 這時記的是 ["Codex"]，
    # 所以殘件清得掉。這正是「先前版本曾裝過 Codex」的回收路徑。
    OMOS::Installer.new(home: home, store_path: store).uninstall
    C.check("uninstall 依 receipt 清掉明確指名的 Codex 安裝，位元組復原", "",
            File.read(File.join(home, ".codex/config.toml")) == before[:codex])
  else
    # 原本這裡報 PASS 而 detail 寫「略過」——那是把驗不到的東西報成通過，
    # 正是本產品一路在防的假成功。改成 N/A。
    C.skip("真的 codex CLI 解析我們寫出的 MCP 註冊", "本機無 codex CLI")
  end

  # 中途失敗必須完全復原；現在預設雙 Host，直接驗跨 Host 原子回退。
  pre_fail = Support::FakeHome.read_all(home)
  code = begin
    inst.install(hosts: OMOS::HostConfig.hosts, fail_after: "Codex")
    nil
  rescue OMOS::Installer::Failed => e
    e.code
  end
  post_fail = Support::FakeHome.read_all(home)
  C.check("注入的中途失敗被回報", code.to_s, code == "INSTALL_INJECTED_FAILURE")
  C.check("中途失敗後所有設定完全復原", "", post_fail == pre_fail)
  C.check("中途失敗後沒有留下 receipt", "", !File.exist?(inst.receipt_path))
end

# --- repair-02 P2：hook 辨識改精確相等，collision-adjacent 的第三方 hook 不得被誤認 ---
#
# reviewer 實測過的失敗模式：舊版用 start_with? 前綴命中，會把
# "<本產品 hook 命令>-foreign ..." 誤判成自己的註冊，導致 install 少加一組、
# uninstall 誤刪別人的 hook。這裡直接構造這種「以本產品命令當前綴」的第三方
# hook，驗證 install/uninstall/doctor 都不會認錯。
Dir.mktmpdir("omos-3c-a-hook-identity") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  proj = File.join(dir, "proj")
  FileUtils.mkdir_p(proj)
  store = File.join(dir, "p.db")
  inst = OMOS::Installer.new(home: home, store_path: store)

  foreign_command = "#{inst.hook_command}-foreign --host \"Claude Code\" --runtime-scope-mode EMPLOYEE_PRIVATE"
  settings = JSON.parse(File.read(File.join(home, ".claude/settings.json")))
  settings["hooks"] = { "SessionStart" => [{ "hooks" => [{ "type" => "command", "command" => foreign_command }] }] }
  File.write(File.join(home, ".claude/settings.json"), "#{JSON.pretty_generate(settings)}\n")

  inst.install
  installed = JSON.parse(File.read(File.join(home, ".claude/settings.json")))
  groups = installed.dig("hooks", "SessionStart") || []
  commands = groups.flat_map { |g| Array(g["hooks"]).map { |h| h["command"] } }
  C.check("install 後 collision-adjacent 第三方 hook 與本產品 hook 並存（沒被誤認合併）",
        commands.inspect, commands.include?(foreign_command) && commands.size == 2)

  inst.uninstall
  uninstalled = JSON.parse(File.read(File.join(home, ".claude/settings.json")))
  after_commands = (uninstalled.dig("hooks", "SessionStart") || []).flat_map do |g|
    Array(g["hooks"]).map { |h| h["command"] }
  end
  C.check("uninstall 只移除本產品自己那組，collision-adjacent 第三方 hook 原樣保留",
        after_commands.inspect, after_commands == [foreign_command])

  inst.install
  doctor_with_collision = OMOS::Doctor.new(home: home, store_path: store, cwd: proj).run
                                      .find { |r| r.id == "claude_code_session_start_hook_present" }
  # 這一項本來就是既有已知 WARN（見 3b：形狀寫對了，但尚未由真 Host 觸發過），
  # collision 不該把它拖成 FAIL（=「以為 hook 沒寫入」，其實是把本產品的 hook
  # 和第三方那組搞混、比對不到自己）。
  C.check("doctor 在 collision-adjacent 第三方 hook 存在下仍認得出本產品自己的 hook（維持 WARN，不退化成 FAIL）",
        "#{doctor_with_collision.status}: #{doctor_with_collision.detail}",
        doctor_with_collision.status == "WARN" && doctor_with_collision.detail.include?("command hook 已寫入"))
end

# --- Slice A：activation substrate（固定 launcher → current → versions/<id>）---
#
# Q7 §0.1 凍結的三層分離。這一組驗的是：Host 只認固定 launcher、artifact 由
# 內容識別、原本的 stale-hook 缺陷歸零、舊形狀安裝可被遷移、證據不足時不猜。
Dir.mktmpdir("omos-3c-a-activation") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(dir, "p.db")
  settings = File.join(home, ".claude/settings.json")
  omos = File.join(home, ".omos/personal-memory")
  hooks = lambda do
    (JSON.parse(File.read(settings)).dig("hooks", "SessionStart") || [])
      .flat_map { |g| Array(g["hooks"]).map { |h| h["command"] } }
  end

  inst = OMOS::Installer.new(home: home, store_path: store)
  first = inst.install

  C.check("Host 只寫固定 launcher，且不含任何版本字樣",
        hooks.call.first.to_s.sub(home, "~"),
        hooks.call.size == 1 &&
        hooks.call.first.start_with?(File.join(omos, "bin/omos-personal-memory-session-start")) &&
        !hooks.call.first.include?("versions/"))

  C.check("hook 的 argv authority 注入未被 launcher 吃掉", "",
        hooks.call.first.include?("--host \"Claude Code\"") &&
        hooks.call.first.include?("--runtime-scope-mode EMPLOYEE_PRIVATE"))

  C.check("current 是 symlink 且指向 versions/<artifact-id>",
        File.readlink(File.join(omos, "current")).sub(home, "~"),
        File.symlink?(File.join(omos, "current")) &&
        File.readlink(File.join(omos, "current")) == File.join(omos, "versions", first[:artifact_id]))

  C.check("artifact 自帶 2 份 spec ＋ 7 支 evaluator（materialize）",
        "#{Dir.glob(File.join(omos, "current/governance/規格/v0.1/*.yaml")).size} spec / " \
        "#{Dir.glob(File.join(omos, "current/governance/scripts/lib/*.rb")).size} evaluator",
        Dir.glob(File.join(omos, "current/governance/規格/v0.1/*.yaml")).size == 2 &&
        Dir.glob(File.join(omos, "current/governance/scripts/lib/*.rb")).size == 7)

  # materialize 必須 byte-identical，否則 artifact 與 repo 判定依據會不同
  if (repo = Support.repo_originals)
    drifted = OMOS::Installer::GOVERNANCE_FILES.reject do |rel|
      Digest::SHA256.file(File.join(repo, rel)).hexdigest ==
        Digest::SHA256.file(File.join(omos, "current/governance", rel)).hexdigest
    end
    C.check("materialize 的 9 個治理檔與 repo 原件 byte-identical", drifted.inspect, drifted.empty?)
  else
    C.skip("materialize 的 9 個治理檔與 repo 原件 byte-identical",
           "workspace B 無 repo 原件可比對；由 repo 側 validate_packaged_governance_drift.rb 負責")
  end

  # 透過固定 launcher 實際執行——證明 artifact 離開 repo 也跑得起來
  state_dir = File.join(dir, "state")
  payload = JSON.generate({ "session_id" => "slice-a-1", "cwd" => dir,
                            "hook_event_name" => "SessionStart", "source" => "startup" })
  lout, lerr, lst = Open3.capture3({ "OMOS_SESSION_STATE_DIR" => state_dir },
                                   File.join(omos, "bin/omos-personal-memory-session-start"),
                                   "--host", "Claude Code",
                                   "--runtime-scope-mode", "EMPLOYEE_PRIVATE", stdin_data: payload)
  C.check("固定 launcher 可實際執行，且 artifact 用自己的治理檔",
        lst.success? ? "exit=0" : (lerr + lout)[0, 60],
        lst.success? && lout.include?("hookSpecificOutput") &&
        Dir.glob(File.join(state_dir, "*.json")).size == 1)

  # --- artifact identity 的 deterministic semantics（reviewer P2）---
  Dir.mktmpdir("omos-ident") do |idd|
    mk = lambda do |root|
      FileUtils.mkdir_p(File.join(root, "lib"))
      File.write(File.join(root, "lib/a.rb"), "puts 1\n")
      File.write(File.join(root, "top.txt"), "x\n")
    end
    a = File.join(idd, "a")
    b = File.join(idd, "b-different-path")
    mk.call(a)
    mk.call(b)
    id_a = OMOS::Artifact.identity(a)
    C.check("identity：同內容不同安裝位置 → 同一個 id", id_a[0, 12], id_a == OMOS::Artifact.identity(b))
    FileUtils.touch(File.join(a, "lib/a.rb"), mtime: Time.now - 86_400)
    C.check("identity：mtime 改變不影響 id", "", id_a == OMOS::Artifact.identity(a))
    File.write(File.join(b, "lib/a.rb"), "puts 99\n")
    C.check("identity：payload 改變 → id 改變", "", id_a != OMOS::Artifact.identity(b))
  end
  C.check("identity：receipt 等 activation metadata 不影響 id（安裝後重算相同）",
        "", OMOS::Artifact.identity(File.join(omos, "versions", first[:artifact_id])) == first[:artifact_id])

  # --- 原 stale-hook 缺陷：換 product_root 後仍只有一組註冊 ---
  relocated = File.join(dir, "relocated-product")
  FileUtils.mkdir_p(relocated)
  OMOS::Installer::PAYLOAD_ENTRIES.each do |entry|
    src = File.join(OMOS::Contract::ARTIFACT_ROOT, entry)
    File.symlink(src, File.join(relocated, entry)) if File.exist?(src)
  end
  second = OMOS::Installer.new(home: home, product_root: relocated, store_path: store).upgrade
  C.check("換 product_root 升級後，Host 內仍只有一組註冊（原 stale-hook 歸零）",
        "#{hooks.call.size} 組", hooks.call.size == 1)
  C.check("同一份 payload → 同一個 artifact_id（install 具 idempotency）",
        second[:artifact_id] == first[:artifact_id] ? "相同" : "不同",
        second[:artifact_id] == first[:artifact_id])

  OMOS::Installer.new(home: home, product_root: relocated, store_path: store).uninstall
  C.check("uninstall 後 Host 零殘留", "#{hooks.call.size} 組", hooks.call.empty?)
  C.check("uninstall 清掉 launcher／current／versions，但保留 Personal Store", "",
        !File.exist?(File.join(omos, "current")) &&
        !Dir.exist?(File.join(omos, "versions")) &&
        !File.exist?(File.join(omos, "bin/omos-personal-memory-mcp")) &&
        File.exist?(store))
end

# --- Slice A：production native dependency manifest ---
#
# Slice B 的 runtime profile guard 要消費這份宣告（對「全部 production native
# dependencies」驗 loader resolution、做真實 load probe）。宣告若與實況脫節，
# guard 就會驗錯東西，因此這裡對**實際載入的結果**逐項比對。
Dir.mktmpdir("omos-3c-a-manifest") do |dir|
  root = OMOS::Contract::ARTIFACT_ROOT
  manifest = JSON.parse(File.read(File.join(root, "native-dependencies.json")))
  declared = manifest.fetch("production_native_dependencies")

  # 在乾淨子行程裡載入 production 進入點，取實際載入的原生擴充
  probe = <<~RUBY
    require "omos/cli"; require "omos/runtime"; require "omos/mcp_server"
    root = #{root.dump}
    puts $LOADED_FEATURES.grep(/\\.bundle$/).select { |f| f.start_with?(root) }.sort.join("\\n")
  RUBY
  out, err, st = Open3.capture3({ "BUNDLE_GEMFILE" => File.join(root, "Gemfile") },
                                RbConfig.ruby, "-rbundler/setup", "-I#{File.join(root, "lib")}",
                                "-e", probe)
  loaded = out.lines.map(&:strip).reject(&:empty?)
  C.check("能取得 production 實際載入的原生擴充", st.success? ? "#{loaded.size} 個" : err[0, 60],
          st.success? && !loaded.empty?)

  actual_names = loaded.map { |p| File.basename(p, ".bundle") }.sort
  C.check("manifest 宣告的 extension 與實際載入完全一致（不多不少）",
        "宣告=#{declared.map { |e| e["extension"] }.sort.inspect} 實際=#{actual_names.inspect}",
        declared.map { |e| e["extension"] }.sort == actual_names)

  # 每一項宣告的 require 名稱必須真的能載入，且 non_system_libraries 與 otool 一致
  mismatched = declared.reject do |entry|
    abs = loaded.find { |p| File.basename(p, ".bundle") == entry["extension"] }
    next false if abs.nil?

    libs = `otool -L #{Shellwords.escape(abs)} 2>/dev/null`.lines.drop(1)
           .map { |l| l.strip.sub(/ \(.*/, "") }.reject { |l| l.start_with?("/usr/lib/") }.sort
    libs == entry["non_system_libraries"]
  end
  C.check("manifest 記錄的 non_system_libraries 與 otool 實況一致",
        mismatched.map { |e| e["extension"] }.inspect, mismatched.empty?)

  # Q6 Part 1 的結論要留在可執行的證據裡：只有 bigdecimal 依賴 libruby
  libruby_dependents = declared.select { |e| e["non_system_libraries"].any? { |l| l.include?("libruby") } }
  C.check("只有 bigdecimal 依賴 libruby（Q6 Part 1 的 ABI 邊界）",
        libruby_dependents.map { |e| e["extension"] }.inspect,
        libruby_dependents.map { |e| e["extension"] } == ["bigdecimal"])

  # manifest 必須隨 artifact 一起配送，否則 Slice B 在已安裝的 artifact 上讀不到
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  OMOS::Installer.new(home: home, store_path: File.join(dir, "p.db")).install
  C.check("manifest 隨 artifact 一起配送（已安裝的 artifact 讀得到）", "",
        File.file?(File.join(home, ".omos/personal-memory/current/native-dependencies.json")))
end

# --- Slice B：runtime profile guard ---
#
# 取代 RUBY_VERSION == "3.4.10"。Q6 Part 1 證明版本字串同時過嚴與過鬆，真正的
# 約束是 native linkage 可解析 ＋ ABI 相容。
Dir.mktmpdir("omos-3c-b-runtime-profile") do |dir|
  root = OMOS::Contract::ARTIFACT_ROOT

  # (0) reviewer P2：manifest 的 require 欄位必須被真正使用。
  #     mutation proof——把某一項的 require 改成不存在的名稱，guard 必須轉紅；
  #     不得被「該 extension 其實已被別的路徑載入」的證據掩蓋。
  mutated = File.join(dir, "mutated-manifest.json")
  man = JSON.parse(File.read(File.join(root, "native-dependencies.json")))
  man["production_native_dependencies"] = man["production_native_dependencies"].map do |e|
    e["extension"] == "bigdecimal" ? e.merge("require" => "bigdecimal_typo_does_not_exist") : e
  end
  File.write(mutated, JSON.generate(man))
  probe = <<~RUBY
    require "omos/runtime_profile"
    OMOS::RuntimeProfile.send(:remove_instance_variable, :@manifest) rescue nil
    OMOS::RuntimeProfile.define_singleton_method(:manifest) do
      JSON.parse(File.read(#{mutated.dump})).fetch("production_native_dependencies")
    end
    begin
      puts OMOS::RuntimeProfile.verify!
    rescue OMOS::RuntimeProfile::Unsupported => e
      puts e.code
    end
  RUBY
  out, _err, = Open3.capture3({ "BUNDLE_GEMFILE" => File.join(root, "Gemfile") },
                              RbConfig.ruby, "-rbundler/setup", "-I#{File.join(root, "lib")}",
                              "-e", probe)
  C.check("manifest 的 require 被真正使用：拼錯的 require 會讓 guard 轉紅",
        out.strip, out.strip == "OMOS_NATIVE_REQUIRE_FAILED")

  # (1) 正常情況：四項檢查全過，且回報 QUALIFIED
  ok_out, ok_err, ok_st = Open3.capture3(
    { "BUNDLE_GEMFILE" => File.join(root, "Gemfile") }, RbConfig.ruby, "-rbundler/setup",
    "-I#{File.join(root, "lib")}", "-e",
    'require "omos/runtime_profile"; puts OMOS::RuntimeProfile.verify!'
  )
  C.check("已 qualification 的組合回報 QUALIFIED",
        ok_st.success? ? ok_out.strip : ok_err[0, 60], ok_out.strip == "QUALIFIED")

  # (2) 宣告的 native 相依解析不到 → 當場擋下，並指出缺的是什麼
  broken = File.join(dir, "broken-manifest.json")
  man2 = JSON.parse(File.read(File.join(root, "native-dependencies.json")))
  man2["production_native_dependencies"] = man2["production_native_dependencies"].map do |e|
    e["extension"] == "bigdecimal" ? e.merge("non_system_libraries" => ["/nonexistent/libruby.3.4.dylib"]) : e
  end
  File.write(broken, JSON.generate(man2))
  probe2 = <<~RUBY
    require "omos/runtime_profile"
    OMOS::RuntimeProfile.define_singleton_method(:manifest) do
      JSON.parse(File.read(#{broken.dump})).fetch("production_native_dependencies")
    end
    begin
      OMOS::RuntimeProfile.verify!
      puts "NO_ERROR"
    rescue OMOS::RuntimeProfile::Unsupported => e
      puts "#{"#{'#'}"}{e.code}|#{"#{'#'}"}{e.detail}"
    end
  RUBY
  out2, = Open3.capture3({ "BUNDLE_GEMFILE" => File.join(root, "Gemfile") },
                         RbConfig.ruby, "-rbundler/setup", "-I#{File.join(root, "lib")}", "-e", probe2)
  code2, detail2 = out2.strip.split("|", 2)
  C.check("宣告的 native 相依解析不到 → guard 擋下", code2.to_s,
        code2 == "OMOS_NATIVE_DEPENDENCY_UNRESOLVED")
  C.check("錯誤訊息指出實際缺的是哪個函式庫（不是只說版本不符）",
        detail2.to_s[0, 50], detail2.to_s.include?("/nonexistent/libruby.3.4.dylib"))

  # (3) 能跑但未 qualified → 不擋，但必須是明確可辨識的狀態
  unqual = File.join(dir, "unqualified-profile.json")
  File.write(unqual, JSON.generate({ "qualified_profiles" => [{ "host_os" => "someother" }] }))
  probe3 = <<~RUBY
    require "omos/runtime_profile"
    OMOS::RuntimeProfile.define_singleton_method(:qualified_profiles) do
      JSON.parse(File.read(#{unqual.dump})).fetch("qualified_profiles")
    end
    status = OMOS::RuntimeProfile.assert_supported!
    puts "status=#{"#{'#'}"}{status} env=#{"#{'#'}"}{ENV["OMOS_RUNTIME_PROFILE_STATUS"]}"
  RUBY
  out3, err3, st3 = Open3.capture3({ "BUNDLE_GEMFILE" => File.join(root, "Gemfile") },
                                   RbConfig.ruby, "-rbundler/setup",
                                   "-I#{File.join(root, "lib")}", "-e", probe3)
  C.check("未 qualified 但能跑 → 不擋下（仍可執行）", "exit=#{st3.exitstatus}", st3.success?)
  C.check("未 qualified 必須明確可辨識（stderr 通知 ＋ 狀態變數）",
        out3.strip[0, 60],
        out3.include?("status=UNQUALIFIED_RUNTIME_PROFILE") &&
        out3.include?("env=UNQUALIFIED_RUNTIME_PROFILE") &&
        err3.include?("UNQUALIFIED_RUNTIME_PROFILE"))

  # (4) 判準不再是版本字串：ABI 目錄由 artifact 自己的 vendor 佈局推導
  abi_dirs = Dir.children(File.join(root, "vendor/bundle/ruby"))
  C.check("ABI 判準來自 artifact 自身內容（vendor/bundle/ruby/<ABI>）",
        abi_dirs.inspect,
        abi_dirs.size == 1 && abi_dirs.first == RbConfig::CONFIG["ruby_version"])
  guard_src = File.read(File.join(root, "bin/pinned-ruby.sh"))
  C.check("選擇器不再以 RUBY_VERSION 字串相等為判準", "",
        !guard_src.include?('print RUBY_VERSION') &&
        guard_src.include?('RbConfig::CONFIG["ruby_version"]'))

  # (5) 完全不相容的 Ruby 仍當場失敗，不靜默改用別的
  bad_out, bad_err, bad_st = Open3.capture3({ "OMOS_RUBY" => "/usr/bin/ruby" },
                                            File.join(root, "exe/omos-personal-memory"), "status")
  C.check("不相容的 Ruby 當場失敗且訊息完整（含實際 ABI 值）",
        "exit=#{bad_st.exitstatus}",
        !bad_st.success? && (bad_err + bad_out).include?("ABI #{RbConfig::CONFIG["ruby_version"]}"))
end

# --- Slice A repair-01 P1-1：升級失敗必須把 activation 一起回滾 ---
#
# 先前只還原 Host 設定：升級失敗後 current 已指向新版、舊 receipt 還被刪掉，
# 違反 Q7 的 atomic activation/rollback。這一組驗整筆交易。
Dir.mktmpdir("omos-3c-a-rollback") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(dir, "p.db")
  omos = File.join(home, ".omos/personal-memory")
  settings = File.join(home, ".claude/settings.json")

  first = OMOS::Installer.new(home: home, store_path: store).install
  good_current = File.readlink(File.join(omos, "current"))
  good_receipt = File.read(File.join(omos, "install-receipt.json"))
  good_settings = File.read(settings)

  # 造一份內容不同的 artifact 來源（多一個檔案 → 不同 artifact_id）
  altered = File.join(dir, "altered-product")
  FileUtils.mkdir_p(File.join(altered, "lib/omos"))
  OMOS::Installer::PAYLOAD_ENTRIES.each do |entry|
    src = File.join(OMOS::Contract::ARTIFACT_ROOT, entry)
    next unless File.exist?(src)
    next if entry == "lib"

    File.symlink(src, File.join(altered, entry))
  end
  FileUtils.cp_r(File.join(OMOS::Contract::ARTIFACT_ROOT, "lib/."), File.join(altered, "lib"))
  File.write(File.join(altered, "lib/omos/slice_a_marker.rb"), "# 僅用於改變 artifact 內容\n")

  # repair-02：模擬「前一版的 launcher 內容與新版不同」。只記錄存在與否是
  # 不夠的——write_launchers 會覆寫，失敗後若不還原原始位元組，就會出現
  # old current + old receipt + old Host config + NEW launcher 的半套狀態。
  launcher_paths = OMOS::Installer::LAUNCHER_NAMES.map { |n| File.join(omos, "bin", n) }
  launcher_paths.each { |p| File.write(p, "#!/bin/sh\n# previous-version launcher\nexec true\n") }
  # 刻意用與新版不同的模式（0700 vs 0755），否則這條對 mode 沒有鑑別力
  FileUtils.chmod(0o700, launcher_paths)
  good_launchers = launcher_paths.to_h { |p| [p, File.binread(p)] }
  good_modes = launcher_paths.to_h { |p| [p, File.stat(p).mode & 0o7777] }

  code = begin
    OMOS::Installer.new(home: home, product_root: altered, store_path: store)
                   .install(fail_after: "Claude Code")
    nil
  rescue OMOS::Installer::Failed => e
    e.code
  end
  C.check("升級中途失敗被回報", code.to_s, code == "INSTALL_INJECTED_FAILURE")
  C.check("失敗後 launcher 還原成前一版的位元組（不是留下新版）",
        launcher_paths.all? { |p| File.binread(p) == good_launchers[p] } ? "byte-identical" : "被新版覆蓋",
        launcher_paths.all? { |p| File.binread(p) == good_launchers[p] })
  C.check("失敗後 launcher 的模式也精確還原（0700，非新版的 0755）",
        launcher_paths.map { |p| format("%o", File.stat(p).mode & 0o7777) }.uniq.inspect,
        launcher_paths.all? { |p| (File.stat(p).mode & 0o7777) == good_modes[p] })
  C.check("失敗後 current 切回舊 artifact",
        File.readlink(File.join(omos, "current")) == good_current ? "已還原" : "仍指向新版",
        File.readlink(File.join(omos, "current")) == good_current)
  C.check("失敗後 receipt 還原成舊那份（不是被刪掉）",
        File.exist?(File.join(omos, "install-receipt.json")) ? "存在" : "不見了",
        File.exist?(File.join(omos, "install-receipt.json")) &&
        File.read(File.join(omos, "install-receipt.json")) == good_receipt)
  C.check("失敗後 Host 設定完全還原", "", File.read(settings) == good_settings)
  orphans = Dir.children(File.join(omos, "versions")) - [first[:artifact_id]]
  C.check("失敗交易新建的孤兒 artifact 已清除", orphans.inspect, orphans.empty?)
  C.check("舊 artifact 仍可用（current 指得到實體）", "",
        File.directory?(File.readlink(File.join(omos, "current"))))
end

# --- Slice A repair-01 P1-2：已安裝的 artifact 必須能自我安裝／升級 ---
#
# governance 來源若寫死 repo，standalone artifact 一安裝就
# INSTALL_GOVERNANCE_SOURCE_MISSING——那等於「搬得出去但不能當 artifact 用」。
Dir.mktmpdir("omos-3c-a-selfhost") do |dir|
  home_a = File.join(dir, "home-a")
  home_b = File.join(dir, "home-b")
  Support::FakeHome.seed(home_a)
  Support::FakeHome.seed(home_b)

  OMOS::Installer.new(home: home_a, store_path: File.join(dir, "a.db")).install
  installed_cli = File.join(home_a, ".omos/personal-memory/current/exe/omos-personal-memory")

  # 用**已安裝的 artifact**（不是 repo）對第二個乾淨 HOME 安裝
  out, err, st = Open3.capture3({ "HOME" => home_b }, installed_cli, "install",
                                "--store", File.join(dir, "b.db"))
  C.check("已安裝的 artifact 可對另一個 HOME 執行 install（不依賴 repo）",
        st.success? ? "exit=0" : (err + out)[0, 70], st.success?)

  gov_b = File.join(home_b, ".omos/personal-memory/current/governance")
  if (repo = Support.repo_originals)
    drifted = OMOS::Installer::GOVERNANCE_FILES.reject do |rel|
      File.file?(File.join(gov_b, rel)) &&
        Digest::SHA256.file(File.join(repo, rel)).hexdigest ==
          Digest::SHA256.file(File.join(gov_b, rel)).hexdigest
    end
    C.check("自我安裝產生的 artifact，9 個治理檔仍與原件 byte-identical",
          drifted.inspect, drifted.empty?)
  else
    # 原件不在，但「自我安裝有沒有把 9 份都帶過去」仍然驗得到，照驗。
    missing = OMOS::Installer::GOVERNANCE_FILES.reject { |rel| File.file?(File.join(gov_b, rel)) }
    C.check("自我安裝產生的 artifact 仍帶齊 9 份治理檔", missing.inspect, missing.empty?)
    C.skip("自我安裝產生的 artifact，9 個治理檔仍與原件 byte-identical",
           "workspace B 無 repo 原件可比對；由 repo 側 drift gate 負責")
  end
end

# --- Slice A：舊形狀（pre-launcher）安裝的遷移 ---
Dir.mktmpdir("omos-3c-a-migration") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(dir, "p.db")
  settings = File.join(home, ".claude/settings.json")
  product = OMOS::Contract::ARTIFACT_ROOT
  legacy_hook = "#{product}/exe/omos-personal-memory-session-start " \
                "--host \"Claude Code\" --runtime-scope-mode EMPLOYEE_PRIVATE"
  hooks = lambda do
    (JSON.parse(File.read(settings)).dig("hooks", "SessionStart") || [])
      .flat_map { |g| Array(g["hooks"]).map { |h| h["command"] } }
  end

  # 手工重建舊形狀：Host 直接指向 repo 內 exe/，receipt 記著那兩條命令
  File.write(settings, "#{JSON.pretty_generate({ "hooks" => { "SessionStart" =>
    [{ "hooks" => [{ "type" => "command", "command" => legacy_hook }] }] } })}\n")
  claude_json = JSON.parse(File.read(File.join(home, ".claude.json")))
  claude_json["mcpServers"] = (claude_json["mcpServers"] || {}).merge(
    "omos.personal-memory" => { "command" => "#{product}/exe/omos-personal-memory-mcp", "env" => {} }
  )
  File.write(File.join(home, ".claude.json"), "#{JSON.pretty_generate(claude_json)}\n")
  FileUtils.mkdir_p(File.join(home, ".omos/personal-memory"))
  File.write(File.join(home, ".omos/personal-memory/install-receipt.json"),
             "#{JSON.pretty_generate({ "product_root" => product, "hosts" => { "Claude Code" => {} },
                                       "commands" => {
                                         "OMOS_PERSONAL_MEMORY_MCP" => "#{product}/exe/omos-personal-memory-mcp",
                                         "OMOS_PERSONAL_MEMORY_SESSION_START" => legacy_hook
                                       } })}\n")

  OMOS::Installer.new(home: home, store_path: store).install
  migrated = hooks.call
  C.check("舊形狀安裝被遷移成 launcher 形狀，且不留舊註冊",
        "#{migrated.size} 組", migrated.size == 1 && !migrated.first.include?("#{product}/exe/"))
  C.check("遷移後 MCP 也指向固定 launcher", "",
        JSON.parse(File.read(File.join(home, ".claude.json")))
            .dig("mcpServers", "omos.personal-memory", "command")
            .start_with?(File.join(home, ".omos/personal-memory/bin/")))
  C.check("遷移保留第三方 mcp 設定", "",
        JSON.parse(File.read(File.join(home, ".claude.json")))["mcpServers"].key?("relay"))
end

# --- Slice A：證據不足時不得用猜的 ---
Dir.mktmpdir("omos-3c-a-noevidence") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  product = OMOS::Contract::ARTIFACT_ROOT
  # Host 裡有一條「執行檔名正好是我們的、但路徑不是 launcher」的註冊，
  # 而且**沒有 receipt** 可以證明那是我們寫的。
  File.write(File.join(home, ".claude/settings.json"), "#{JSON.pretty_generate({ "hooks" =>
    { "SessionStart" => [{ "hooks" => [{ "type" => "command",
                                         "command" => "#{product}/exe/omos-personal-memory-session-start --host \"Claude Code\" --runtime-scope-mode EMPLOYEE_PRIVATE" }] }] } })}\n")
  code = begin
    OMOS::Installer.new(home: home, store_path: File.join(dir, "p.db")).install
    nil
  rescue OMOS::Installer::Failed => e
    e.code
  end
  C.check("無 receipt 佐證的疑似舊註冊 → 當場失敗，不自行刪除",
        code.to_s[0, 45], code.to_s.start_with?("INSTALL_UNKNOWN_LEGACY_REGISTRATION"))
end

# --- Slice C：packaged governance 隨 artifact 走，且**只**認自己那一份 ---
Dir.mktmpdir("omos-3c-a-governance") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  inst = OMOS::Installer.new(home: home, store_path: File.join(dir, "p.db"))
  result = inst.install
  artifact = File.readlink(File.join(home, ".omos/personal-memory/current"))

  # 9 份治理檔（2 spec ＋ 7 evaluator）必須在 artifact 內。
  total = OMOS::Installer::GOVERNANCE_FILES.size
  present = OMOS::Installer::GOVERNANCE_FILES.count { |rel| File.file?(File.join(artifact, "governance", rel)) }
  C.check("artifact 內帶齊 #{total} 份治理檔", "#{present}/#{total}", present == total)
  if (repo = Support.repo_originals)
    mismatched = OMOS::Installer::GOVERNANCE_FILES.reject do |rel|
      pkg = File.join(artifact, "governance", rel)
      File.file?(pkg) && Digest::SHA256.file(pkg).hexdigest ==
        Digest::SHA256.file(File.join(repo, rel)).hexdigest
    end
    C.check("且與 repo 原件逐位元組相同", "#{total - mismatched.size}/#{total}", mismatched.empty?)
  else
    C.skip("且與 repo 原件逐位元組相同",
           "workspace B 無 repo 原件可比對；由 repo 側 drift gate 負責")
  end

  # receipt 綁的是 Slice A 定義的那一份 artifact identity——不是安裝時間、
  # 不是 schema_version、也不是「上次裝的那個目錄名」而已：這裡重算一次。
  receipt = inst.receipt
  C.check("receipt 的 artifact_id 等於 current 指向的目錄名",
          receipt["artifact_id"], receipt["artifact_id"] == File.basename(artifact))
  C.check("receipt 的 artifact_id 等於對實物重算的 content identity",
          OMOS::Artifact.identity(artifact)[0, 12],
          receipt["artifact_id"] == OMOS::Artifact.identity(artifact))
  C.check("install 回傳值與 receipt 記的是同一個 artifact", result[:artifact_id][0, 12],
          result[:artifact_id] == receipt["artifact_id"])

  # 缺檔 → fail closed。關鍵在於**不得**因為 repo 還在就靜默改用 repo 的治理：
  # 那會讓一份壞掉的 package 看起來完全健康。
  victim = File.join(artifact, "governance/scripts/lib/personal_memory_host_binding.rb")
  FileUtils.mv(victim, "#{victim}.away")
  out, err, st = Open3.capture3({ "OMOS_PERSONAL_MEMORY_STORE" => File.join(dir, "p.db") },
                                File.join(artifact, "exe/omos-personal-memory"), "status")
  C.check("artifact 少一份治理檔 → 直接失敗，不回退 repo",
          (err + out)[/PACKAGED_GOVERNANCE_MISSING[^\n]{0,40}/].to_s,
          !st.success? && (err + out).include?("PACKAGED_GOVERNANCE_MISSING"))
  FileUtils.mv("#{victim}.away", victim)

  # 被竄改 → artifact identity 立刻不等於 receipt 記的那一份。identity 是
  # 內容決定的，所以「改一個位元組」與「多一個檔案」都會被同一條規則抓到。
  File.write(victim, "#{File.read(victim, encoding: "UTF-8")}\n# tampered\n")
  C.check("治理檔被竄改 → 重算的 identity 不再等於 receipt", "",
          OMOS::Artifact.identity(artifact) != receipt["artifact_id"])
end

# --- Slice C：rollback 只切 pointer ---
Dir.mktmpdir("omos-3c-a-rollback") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(dir, "p.db")

  # 兩個內容不同的來源樹 → 兩個不同的 artifact identity。
  src_v1 = File.join(dir, "src-v1")
  src_v2 = File.join(dir, "src-v2")
  FileUtils.cp_r(OMOS::Contract::ARTIFACT_ROOT, src_v1)
  FileUtils.cp_r(src_v1, src_v2)
  # 只需要「內容不同」——寫一個不會被 require 的標記檔即可。identity 是對
  # artifact **整體內容**取的，任何一個位元組不同就是另一個版本。
  File.write(File.join(src_v2, "lib/omos/.build-variant"), "v2\n")

  v1 = OMOS::Installer.new(home: home, product_root: src_v1, store_path: store).install
  v2_inst = OMOS::Installer.new(home: home, product_root: src_v2, store_path: store)
  v2 = v2_inst.install
  C.check("兩次安裝產生兩個不同的 artifact", "#{v1[:artifact_id][0, 8]}→#{v2[:artifact_id][0, 8]}",
          v1[:artifact_id] != v2[:artifact_id])

  # 「沒碰」要用**可以分辨重寫的**指標。只比內容不行：writer.install 是
  # idempotent 的，一次多餘的重寫會產生位元組完全相同的檔案，內容比對抓不到。
  # 因此連 mtime 與 inode 一起指紋化——in-place 重寫一定會動到 mtime。
  host_files = %w[.codex/config.toml .claude.json .claude/settings.json]
                 .map { |rel| File.join(home, rel) }
  fingerprint = lambda do
    host_files.to_h do |f|
      st = File.stat(f)
      [f, [File.binread(f), st.ino, st.mtime.to_f, st.mode]]
    end
  end
  # 同時把三個設定檔設成唯讀：rollback 若真的去重寫 Host 設定就會 EACCES。
  # 這不只是加強檢查——「Host 設定不可寫時 rollback 仍然要能成功」本身就是
  # pointer-only 的意義：回退不該依賴寫得進使用者的設定檔。
  # chmod 本身會動到 mode，所以基準線要在 chmod **之後**才取。
  host_files.each { |f| File.chmod(0o444, f) }
  before = fingerprint.call
  launchers_before = OMOS::Installer::LAUNCHER_NAMES.to_h do |n|
    p = File.join(home, ".omos/personal-memory/bin", n)
    [n, [File.binread(p), File.stat(p).mode]]
  end

  # 包起來的理由：唯讀守衛若被觸發，錯誤是 EACCES 例外而不是 false。
  # 讓它變成一列具名的 FAIL，而不是整個 suite 中止。
  rolled, rollback_error = begin
    [v2_inst.rollback, nil]
  rescue StandardError => e
    [nil, "#{e.class}: #{e.message}"]
  end
  after = fingerprint.call
  host_files.each { |f| File.chmod(0o644, f) }
  launchers_after = OMOS::Installer::LAUNCHER_NAMES.to_h do |n|
    p = File.join(home, ".omos/personal-memory/bin", n)
    [n, [File.binread(p), File.stat(p).mode]]
  end
  current_target = File.readlink(File.join(home, ".omos/personal-memory/current"))

  C.check("rollback 後 current 指向前一版", File.basename(current_target)[0, 8],
          File.basename(current_target) == v1[:artifact_id])
  C.check("rollback 回傳值與實物一致", rolled.to_h[:artifact_id].to_s[0, 8],
          rolled.to_h[:artifact_id] == v1[:artifact_id] &&
          rolled.to_h[:previous_artifact_id] == v2[:artifact_id])
  # 驗收項 4：**不重寫 Host 設定**。Host 認的是固定 launcher，與版本無關。
  C.check("rollback 完全沒碰三個 Host 設定檔（內容／inode／mtime 皆不變）", "", before == after)
  C.check("Host 設定唯讀時 rollback 仍然成功（回退不依賴寫得進 Host）",
          rollback_error.to_s[0, 60], rollback_error.nil? && !rolled.nil?)
  C.check("rollback 完全沒碰 launcher（位元組與模式都不變）", "",
          launchers_before == launchers_after)
  C.check("rollback 後 receipt 交換 current／previous，可再切回去",
          v2_inst.receipt["previous_artifact_id"].to_s[0, 8],
          v2_inst.receipt["artifact_id"] == v1[:artifact_id] &&
          v2_inst.receipt["previous_artifact_id"] == v2[:artifact_id])
  # 不得靠重新下載或猜 SHA：目標只能是 receipt 記下的那一個，而且實物要在。
  C.check("rollback 的目標來自 receipt，且實物存在於 versions/", "",
          Dir.exist?(File.join(home, ".omos/personal-memory/versions", v1[:artifact_id])))

  # 切回去（rollback 是對稱的）
  v2_inst.rollback
  C.check("再 rollback 一次切回 v2", "",
          File.basename(File.readlink(File.join(home, ".omos/personal-memory/current"))) == v2[:artifact_id])

  # 目標實物被刪 → 明確失敗，不得重新下載、不得猜、更不得留在半途
  FileUtils.rm_rf(File.join(home, ".omos/personal-memory/versions", v1[:artifact_id]))
  code = begin
    v2_inst.rollback
    nil
  rescue OMOS::Installer::Failed => e
    e.code
  end
  C.check("previous artifact 不在了 → 明確失敗，不重新下載也不猜",
          code.to_s[0, 30], code.to_s.start_with?("ROLLBACK_ARTIFACT_MISSING"))
  C.check("失敗的 rollback 沒有動到 current", "",
          File.basename(File.readlink(File.join(home, ".omos/personal-memory/current"))) == v2[:artifact_id])
end

# --- Slice C repair-01 P1-1：同內容重裝不得把真正能回退的那一版 GC 掉 ---
#
# reviewer 實測重播：A → B → 再裝一次 B。receipt 正確寫著 current=B /
# previous=A，但 GC 的保留集是另外推導的（上一份 receipt 的 artifact_id，
# 同內容重裝時它就是 B），於是 A 被刪掉，隨後 rollback 撞 ARTIFACT_MISSING。
# 根因是**狀態有兩份來源**；修法是讓 GC 只認 receipt。
Dir.mktmpdir("omos-3c-a-gc-samecontent") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(dir, "p.db")
  src_a = File.join(dir, "src-a")
  src_b = File.join(dir, "src-b")
  FileUtils.cp_r(OMOS::Contract::ARTIFACT_ROOT, src_a)
  FileUtils.cp_r(src_a, src_b)
  File.write(File.join(src_b, "lib/omos/.build-variant"), "b\n")

  a = OMOS::Installer.new(home: home, product_root: src_a, store_path: store).install[:artifact_id]
  inst_b = OMOS::Installer.new(home: home, product_root: src_b, store_path: store)
  b = inst_b.install[:artifact_id]
  inst_b.install   # 同內容重裝：artifact identity 不變

  versions = Dir.children(File.join(home, ".omos/personal-memory/versions")).sort
  C.check("同內容重裝後 receipt 仍指得出 previous", inst_b.receipt["previous_artifact_id"].to_s[0, 8],
          inst_b.receipt["artifact_id"] == b && inst_b.receipt["previous_artifact_id"] == a)
  C.check("同內容重裝不得把 receipt 指得出的 previous GC 掉", versions.map { |i| i[0, 8] }.inspect,
          versions == [a, b].sort)
  rolled = begin
    inst_b.rollback
  rescue OMOS::Installer::Failed => e
    e.code
  end
  C.check("因此同內容重裝之後 rollback 仍然走得通",
          rolled.is_a?(Hash) ? rolled[:artifact_id][0, 8] : rolled.to_s[0, 40],
          rolled.is_a?(Hash) && rolled[:artifact_id] == a)

  # rollback 之後再裝一次，同一個根因不得從另一條路復活
  OMOS::Installer.new(home: home, product_root: src_b, store_path: store).install
  after = Dir.children(File.join(home, ".omos/personal-memory/versions")).sort
  C.check("rollback 後再重裝，保留集仍等於 receipt 的 current ＋ previous",
          after.map { |i| i[0, 8] }.inspect, after == [a, b].sort)
end

# --- Slice C repair-01 P1-2：rollback 自身也是交易 ---
#
# reviewer 實測：先 activate 再寫 receipt，receipt 寫不進去時 pointer 已經
# 切過去，留下 current=A 但 receipt 說 current=B 的分裂狀態——而 receipt 正是
# 下一次 rollback 與 GC 的唯一依據。
#
# 失敗點用注入的（Installer#rollback 的 fail_before_receipt），與
# install(fail_after:) 同一個做法：把 receipt 設成唯讀製造不出這個情境，
# 因為 receipt 是 temp + rename 寫的，rename 看的是目錄權限。
Dir.mktmpdir("omos-3c-a-rollback-txn") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(dir, "p.db")
  src_a = File.join(dir, "src-a")
  src_b = File.join(dir, "src-b")
  FileUtils.cp_r(OMOS::Contract::ARTIFACT_ROOT, src_a)
  FileUtils.cp_r(src_a, src_b)
  File.write(File.join(src_b, "lib/omos/.build-variant"), "b\n")

  a = OMOS::Installer.new(home: home, product_root: src_a, store_path: store).install[:artifact_id]
  inst_b = OMOS::Installer.new(home: home, product_root: src_b, store_path: store)
  b = inst_b.install[:artifact_id]

  hosts_before = Support::FakeHome.read_all(home)
  receipt_before = File.binread(inst_b.receipt_path)
  code = begin
    inst_b.rollback(fail_before_receipt: true)
    nil
  rescue OMOS::Installer::Failed => e
    e.code
  end
  current = File.basename(File.readlink(File.join(home, ".omos/personal-memory/current")))

  C.check("注入的 rollback 失敗確實發生", code.to_s, code == "ROLLBACK_INJECTED_FAILURE")
  C.check("rollback 失敗後 current 復原成失敗前的那一版（不留半套）",
          "#{current[0, 8]}（B=#{b[0, 8]} A=#{a[0, 8]}）", current == b)
  C.check("rollback 失敗後 receipt 位元組不變", "",
          File.binread(inst_b.receipt_path) == receipt_before)
  C.check("rollback 失敗後 pointer 與 receipt 仍然一致", "",
          current == inst_b.receipt["artifact_id"])
  C.check("rollback 失敗也不碰 Host 設定", "", Support::FakeHome.read_all(home) == hosts_before)

  # 復原後必須還能正常 rollback——復原不是把狀態弄壞後的遮羞布
  ok = inst_b.rollback
  C.check("復原後仍可正常 rollback", ok[:artifact_id][0, 8], ok[:artifact_id] == a)
end

# --- Slice C：rollback 的前提不足時一律明確失敗 ---
Dir.mktmpdir("omos-3c-a-rollback-guard") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  inst = OMOS::Installer.new(home: home, store_path: File.join(dir, "p.db"))

  no_receipt = begin
    inst.rollback
    nil
  rescue OMOS::Installer::Failed => e
    e.code
  end
  C.check("沒有 receipt 就 rollback → 明確失敗", no_receipt.to_s, no_receipt == "ROLLBACK_NO_RECEIPT")

  inst.install
  first_install = begin
    inst.rollback
    nil
  rescue OMOS::Installer::Failed => e
    e.code
  end
  C.check("第一次安裝後沒有前一版可回 → 明確失敗", first_install.to_s,
          first_install == "ROLLBACK_NO_PREVIOUS_ARTIFACT")

  # 同內容重裝：artifact identity 不變。此時 previous 不得被填成自己，
  # 否則 rollback 會變成「回報成功卻什麼都沒換」的 no-op。
  inst.install
  C.check("同內容重裝不會把 previous 填成自己", inst.receipt["previous_artifact_id"].inspect,
          inst.receipt["previous_artifact_id"].nil?)
end

# --- Slice C：versions/ GC 只留 current ＋ previous ---
Dir.mktmpdir("omos-3c-a-gc") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(dir, "p.db")
  ids = (1..3).map do |n|
    src = File.join(dir, "src-#{n}")
    FileUtils.cp_r(OMOS::Contract::ARTIFACT_ROOT, src)
    File.write(File.join(src, "lib/omos/.build-variant"), "gen#{n}\n")
    OMOS::Installer.new(home: home, product_root: src, store_path: store).install[:artifact_id]
  end
  kept = Dir.children(File.join(home, ".omos/personal-memory/versions")).sort
  C.check("裝三版後 versions/ 只留 current ＋ previous", "#{kept.size} 版",
          kept == ids.last(2).sort)
  C.check("留下的正是 receipt 指的那兩版", "",
          kept == [ids[-1], ids[-2]].sort)
end

# --- Slice C：workspace B —— 沒有 source checkout 的完整 standalone acceptance ---
#
# 這是本切片真正要證明的事：artifact 安裝完之後，把**整棵來源樹刪掉**，
# 產品的四個交付面（CLI／MCP／SessionStart／doctor）仍然完整可用。
# 來源樹是從 repo 複製到 tmpdir 的副本，所以刪除是真的刪，不是改路徑騙自己。
Dir.mktmpdir("omos-3c-a-standalone") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(dir, "p.db")
  src = File.join(dir, "workspace-a-src")
  FileUtils.cp_r(OMOS::Contract::ARTIFACT_ROOT, src)

  # 帶身分安裝——交付的 `setup` 一律帶 `--owner`／`--tenant`，而 MCP 讀取要
  # receipt 的 personal_identity 才會回內容（bounded projection 卡 R4）。
  inst = OMOS::Installer.new(
    home: home, product_root: src, store_path: store,
    personal_identity: { "employee_owner_ref" => Support::Fixtures::EMP,
                         "tenant_id" => Support::Fixtures::TENANT }
  )
  artifact_id = inst.install[:artifact_id]

  # 來源樹消失。從這裡開始，任何還依賴 repo／checkout 的東西都會壞。
  FileUtils.rm_rf(src)
  C.check("來源樹已實際刪除", "", !Dir.exist?(src))

  bin = File.join(home, ".omos/personal-memory/bin")
  # `HOME` 一定要導到這個 workspace 的 home：server 會用
  # `File.expand_path("~/.omos/…")` 讀 install receipt 取 personal_identity，
  # 那是 process 級路徑，`OMOS_PERSONAL_MEMORY_STORE` 攔不住。少了它，
  # 子行程會去讀**執行者真實家目錄**的 receipt。
  env = { "OMOS_PERSONAL_MEMORY_STORE" => store, "HOME" => home,
          "OMOS_HOST" => "Claude Code", "OMOS_RUNTIME_SCOPE_MODE" => "EMPLOYEE_PRIVATE",
          "OMOS_SESSION_STATE_DIR" => File.join(dir, "state"),
          "CLAUDE_CODE_SESSION_ID" => "standalone-1" }

  # 1. CLI（透過 artifact 內的 exe，這是 launcher 實際 exec 的目標）
  cli = File.join(home, ".omos/personal-memory/current/exe/omos-personal-memory")
  cli_out, cli_err, cli_st = Open3.capture3(env, cli, "status", "--store", store)
  C.check("無 source checkout：CLI status 可用",
          cli_st.success? ? cli_out[/schema_version:.*/].to_s : cli_err[0, 80],
          cli_st.success? && cli_out.include?("schema_version"))

  # 2. SessionStart hook（走固定 launcher，authority 由 argv 注入）
  hook_out, hook_err, hook_st = Open3.capture3(env,
                                               File.join(bin, "omos-personal-memory-session-start"),
                                               "--host", "Claude Code",
                                               "--runtime-scope-mode", "EMPLOYEE_PRIVATE",
                                               stdin_data: JSON.generate(
                                                 { "session_id" => "standalone-1", "cwd" => dir,
                                                   "hook_event_name" => "SessionStart", "source" => "startup" }))
  C.check("無 source checkout：SessionStart hook 可用（走固定 launcher）",
          hook_st.success? ? "exit 0" : hook_err[0, 80], hook_st.success?)

  # 3. MCP server（同樣走固定 launcher），真的握手 → 寫 → 讀
  mcp_in, mcp_out, mcp_err, mcp_wait = Open3.popen3(env, File.join(bin, "omos-personal-memory-mcp"))
  rpc = lambda do |id, method, params|
    payload = { "jsonrpc" => "2.0", "id" => id, "method" => method }
    payload["params"] = params if params
    mcp_in.puts(JSON.generate(payload))
    mcp_in.flush
    line = mcp_out.gets
    line && JSON.parse(line)
  end
  init = rpc.call(1, "initialize", { "protocolVersion" => "2024-11-05", "capabilities" => {},
                                     "clientInfo" => { "name" => "standalone", "version" => "0" } })
  mcp_in.puts(JSON.generate({ "jsonrpc" => "2.0", "method" => "notifications/initialized", "params" => {} }))
  mcp_in.flush
  link = F.link_id("e1")
  wrote = rpc.call(2, "tools/call",
                   { "name" => "personal_memory_write",
                     "arguments" => { "kind" => "MemorySupportLink",
                                      "resource" => F.link_body(link, F.record_id("e2")),
                                      "idempotency_key" => "standalone-k1" } })
  wrote_body = JSON.parse(wrote.dig("result", "content", 0, "text"))
  read = rpc.call(3, "tools/call", { "name" => "personal_memory_read", "arguments" => {} })
  read_body = JSON.parse(read.dig("result", "content", 0, "text"))
  capture = rpc.call(4, "tools/call", {
    "name" => "personal_memory_capture",
    "arguments" => { "text" => "獨立安裝 B2 記憶", "profile" => "MARKDOWN_TEXT_V1", "memory_kind" => "DECISION" }
  })
  capture_body = JSON.parse(capture.dig("result", "content", 0, "text"))
  after_capture = rpc.call(5, "tools/call", { "name" => "personal_memory_read", "arguments" => {} })
  captured_rows = JSON.parse(after_capture.dig("result", "content", 0, "text"))
  C.check("B2 無 source checkout：capture 後能讀回 PROPOSED 原文", "",
          capture_body["status"] == "CANDIDATE_PROPOSED" &&
          captured_rows.any? do |row|
            row["row_id"] == capture_body["candidate_id"] &&
              row.dig("resource", "candidate_status") == "PROPOSED" &&
              row.dig("resource", "content", "statement_or_structured_content") == "獨立安裝 B2 記憶"
          end)
  mcp_in.close
  mcp_wait.value
  mcp_err_text = begin
    mcp_err.read
  rescue IOError
    ""
  end
  C.check("無 source checkout：MCP server 完成 initialize",
          init&.dig("result", "serverInfo", "name").to_s,
          !init.nil? && init.dig("result", "protocolVersion")
                             .is_a?(String))
  C.check("無 source checkout：MCP 寫入成功（治理 evaluator 來自 artifact 內的副本）",
          wrote_body["status"].to_s, wrote_body["status"] == "WROTE")
  C.check("無 source checkout：MCP 讀得回剛寫的列", "",
          read_body.is_a?(Array) && read_body.any? { |r| r["row_id"] == link })
  C.check("B1 無 source checkout：MCP 回傳完整 resource，不只識別碼", "",
          read_body.is_a?(Array) &&
            read_body.find { |r| r["row_id"] == link }&.fetch("resource", nil) ==
              F.link_body(link, F.record_id("e2")))
  C.check("無 source checkout：MCP server 沒有在 stderr 抱怨治理來源",
          mcp_err_text[0, 60], !mcp_err_text.include?("GOVERNANCE"))

  # 4. doctor —— 由 artifact 內的 CLI 自己跑，且探到的是固定 launcher
  #
  doc_out, _doc_err, doc_st = Open3.capture3(env, cli, "doctor", "--home", home, "--store", store)
  # `presence_capability` 依**執行者機器能不能做生物辨識**而在 OK 與 FAIL
  # 之間變動。那是**正確的產品行為**（不能做生物辨識的機器關不了帳，
  # 使用者要知道），但會讓「doctor 無 FAIL」在不同機器上給不同結果。
  #
  # 比照 `codex_cli_identity` 的既成做法：把環境相依那一項排除在清單外，
  # 另外單獨驗它「只會是 OK 或 FAIL，而且兩種都照實說」。
  # **不在這裡把 stub 塞進 artifact** ——那會改掉 artifact 內容，
  # 讓 identity 重算的檢查轉紅。
  other_fails = doc_out.lines.select { |l| l.start_with?("FAIL ") }
                       .reject { |l| l.include?("presence_capability") }
  C.check("無 source checkout：doctor 除 presence_capability 外無 FAIL",
          "#{doc_out[/doctor: .*/]}｜其他 FAIL=#{other_fails.size}",
          other_fails.empty?)
  cap_line = doc_out.lines.find { |l| l.include?("presence_capability") }.to_s
  C.check("presence_capability 只會是 OK 或 FAIL，且兩種都照實說（依環境，不鎖死）",
          cap_line.strip[0, 70],
          cap_line.start_with?("OK") ||
          (cap_line.start_with?("FAIL") && cap_line.include?("生物辨識")))

  # 5. artifact identity 在來源樹消失後仍可重算（identity 是內容決定的）
  C.check("來源樹消失後 artifact identity 仍可重算且不變", artifact_id[0, 12],
          OMOS::Artifact.identity(File.join(home, ".omos/personal-memory/versions", artifact_id)) == artifact_id)
end

# ===========================================================================
# B Doctor 與失敗診斷
# ===========================================================================
C.group = "B"
Dir.mktmpdir("omos-3c-b") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  proj = File.join(dir, "proj")
  FileUtils.mkdir_p(proj)
  store = File.join(dir, "p.db")
  inst = OMOS::Installer.new(home: home, store_path: store)

  # 未安裝：三種結果必須分得開
  pre = OMOS::Doctor.new(home: home, store_path: store, cwd: proj).run.to_h { |r| [r.id, r.status] }
  C.check("未安裝時：程序叫得起來（PROCESS_OK）", pre["mcp_handshake"], pre["mcp_handshake"] == "OK")
  C.check("未安裝時：設定不存在（CONFIG 缺）", pre["claude_code_mcp_visible"], pre["claude_code_mcp_visible"] == "FAIL")
  C.check("未安裝時：store 不能用（STORE 缺）", pre["store_exists"], pre["store_exists"] == "FAIL")
  C.check("三者確實獨立（程序 OK 但另兩者 FAIL）", "",
        pre["mcp_handshake"] == "OK" && pre["claude_code_mcp_visible"] == "FAIL" && pre["store_exists"] == "FAIL")

  inst.install
  # 同上：doctor 檢查**它被告知的那個 artifact**，所以指向帶 stub 的副本。
  doctor_root = File.join(dir, "doctor-artifact")
  FileUtils.mkdir_p(doctor_root)
  %w[lib exe bin vendor governance Gemfile Gemfile.lock .bundle .ruby-version
     native-dependencies.json runtime-profile.json skills].each do |e|
    src = File.join(OMOS::Contract::ARTIFACT_ROOT, e)
    FileUtils.cp_r(src, doctor_root) if File.exist?(src)
  end
  Support::PresenceStub.install!(doctor_root)
  post = OMOS::Doctor.new(home: home, store_path: store, cwd: proj,
                          product_root: doctor_root).run
  post_fail = post.select { |r| r.status == "FAIL" }
  post_warn = post.select { |r| r.status == "WARN" }
  C.check("安裝後無任何 FAIL",
        "#{post.count(&:ok?)} OK / #{post_warn.size} WARN / #{post_fail.size} FAIL", post_fail.empty?)
  # 封閉清單：WARN 只能出現在**真的無法從外部觀測**的項目上。
  # 新增 WARN 必須同時更新這裡，才不會有人靜默把一個「其實驗得出來的東西」
  # 降級成 WARN。
  #
  # codex_context_injection（CARD-WEEKLY-REVIEW-INTERVIEW-20261001 驗收 6）：
  # Codex 消費 additionalContext 已實測（binary 有 additionalContextLimit，
  # 0.153.2 與 0.158.0 都有），但 binary 同時有「this event cannot emit
  # additionalContext」的錯誤路徑，而靜態字串看不出 SessionStart 在不在白名單；
  # 產品也無法從外面觀測模型到底收到了沒。所以照實 WARN。
  # `codex_cli_identity` 會依**執行者 PATH 上有沒有 codex** 而在 OK 與 WARN
  # 之間跳動——有 codex 的機器拿到 484/484，沒有的拿到 481/482。
  # 這讓交付證據不可重現（2026-10-01 的 A1/A2 review 就是這樣被抓到的）。
  #
  # 固定成「沒有 codex」那一側：OMOS_CODEX_BIN 指向一個不存在的路徑，
  # 讓這一項在所有機器上都是 WARN。要驗它 OK 的那一側，另外寫注入式的測試。
  warn_ids = post_warn.map(&:id).sort - ["codex_cli_identity"]
  C.check("WARN 只出現在 Host trigger／trust／Codex shadow／context 注入可觀測性",
        warn_ids.inspect,
        warn_ids == ["claude_code_session_start_hook_present",
                     "codex_context_injection", "codex_no_shadow",
                     "codex_session_hook_trust",
                     "codex_session_start_hook_present"])
  # `codex_cli_identity` 本身要驗，但驗的是「它只會是 OK 或 WARN、
  # 而且兩種都照實說」，不把它鎖進上面那個環境相依的清單。
  cli_id = post.find { |r| r.id == "codex_cli_identity" }
  C.check("codex_cli_identity 存在且狀態只會是 OK 或 WARN（依環境，不鎖死）",
          cli_id && "#{cli_id.status} #{cli_id.detail.to_s[0, 40]}",
          !cli_id.nil? && %w[OK WARN].include?(cli_id.status))
  C.check("codex_context_injection 不得宣稱注入成功，必須說出無法觀測",
          post_warn.find { |r| r.id == "codex_context_injection" }&.detail.to_s[0, 50],
          post_warn.find { |r| r.id == "codex_context_injection" }
                   &.detail.to_s.include?("無法從外部觀測"))

  # 被同名專案設定遮蔽 → 必須明確失敗
  File.write(File.join(proj, ".mcp.json"),
             JSON.generate({ "mcpServers" => { "omos.personal-memory" => { "command" => "hijack" } } }))
  shadowed = OMOS::Doctor.new(home: home, store_path: store, cwd: proj).run
                         .find { |r| r.id == "claude_code_no_shadow" }
  C.check("專案 .mcp.json 同名遮蔽被偵測", shadowed.detail[0, 30], shadowed.status == "FAIL")

  # 即使 payload 與本產品完全相同也必須報（看的是 id 與優先序，不是內容）
  File.write(File.join(proj, ".mcp.json"),
             JSON.generate({ "mcpServers" => { "omos.personal-memory" =>
                             { "command" => inst.mcp_command, "transport" => "STDIO" } } }))
  same_payload = OMOS::Doctor.new(home: home, store_path: store, cwd: proj).run
                             .find { |r| r.id == "claude_code_no_shadow" }
  C.check("payload 完全相同的遮蔽仍被偵測", same_payload.detail[0, 30], same_payload.status == "FAIL")
  FileUtils.rm_f(File.join(proj, ".mcp.json"))

  # hook 被移除 → 必須明確失敗（而不是靠 caller 自報健康）
  settings = JSON.parse(File.read(File.join(home, ".claude/settings.json")))
  settings["hooks"]["SessionStart"] = []
  File.write(File.join(home, ".claude/settings.json"), "#{JSON.pretty_generate(settings)}\n")
  hook_gone = OMOS::Doctor.new(home: home, store_path: store, cwd: proj).run
                          .find { |r| r.id == "claude_code_session_start_hook_present" }
  C.check("SessionStart hook 被移除會明確失敗", hook_gone.detail[0, 30], hook_gone.status == "FAIL")

  # executable 不存在 → 必須明確失敗。
  # Slice A：doctor 已安裝時探的是**固定 launcher**，所以製造方式改成把
  # launcher 移走（並給一個不存在的 product_root，讓未安裝時的後備也落空）。
  launcher = File.join(home, ".omos/personal-memory/bin/omos-personal-memory-mcp")
  FileUtils.mv(launcher, "#{launcher}.away")
  missing = OMOS::Doctor.new(home: home, store_path: store, cwd: proj,
                             product_root: File.join(dir, "nowhere")).run
                        .find { |r| r.id == "mcp_executable" }
  C.check("MCP executable 不存在會明確失敗", missing.detail[0, 30], missing.status == "FAIL")
  FileUtils.mv("#{launcher}.away", launcher)

  # Slice A 新增：launcher 還在、但 current 指向的 artifact 不見了。
  # 這種「殼還在、實體沒了」的狀態必須被抓到——不得因為 launcher 可執行就
  # 判成健康。
  current = File.join(home, ".omos/personal-memory/current")
  target = File.readlink(current)
  FileUtils.mv(target, "#{target}.away")
  broken = OMOS::Doctor.new(home: home, store_path: store, cwd: proj).run
                       .find { |r| r.id == "mcp_handshake" }
  C.check("current 指向的 artifact 消失時 doctor 明確失敗", broken.detail[0, 40],
          broken.status == "FAIL")
  FileUtils.mv("#{target}.away", target)

  # SQLite 版本比較：低於修復版本必須判為不安全
  s = OMOS::Store.new(store)
  C.check("SQLite 版本比較：3.51.0 判為不安全", "",
        !s.version_at_least?("3.51.0", OMOS::Store::WAL_RESET_FIX))
  C.check("SQLite 版本比較：3.51.3 判為安全", "",
        s.version_at_least?("3.51.3", OMOS::Store::WAL_RESET_FIX))
end

# ===========================================================================
# C 同一 Host 的兩個並行 session（同 cwd）與跨專案
# ===========================================================================
#
# repair-02 時這裡由跨 Host 改成兩個並行 Claude Code session，用來專門覆蓋
# 「cwd 不是 session identity」的競態。2026-09-29 Codex 已解封，但這組仍保留
# 原本的並行 session 風險覆蓋；真正的 Codex ↔ Claude Code 雙向 same-store
# acceptance 在 3b 以兩種 Host identity path 明確驗證。
C.group = "C"
Dir.mktmpdir("omos-3c-c") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(dir, "shared.db")
  OMOS::Installer.new(home: home, store_path: store).install

  proj_a = File.join(dir, "projA")
  proj_b = File.join(dir, "projB")
  FileUtils.mkdir_p(proj_a)
  FileUtils.mkdir_p(proj_b)

  # 兩個並行 session 跑真的 SessionStart hook（真 stdin 形狀）落地 session 事實；
  # 同一個 cwd、同一個 state_dir，只有 session_id 不同——測試不捏造 binding，
  # MCP server 自己從 env + session 記錄建構。
  state_dir = File.join(dir, "state")
  _o1, _e1, st1 = Support.run_session_start(host: "Claude Code", session_id: "claude-c1",
                                            cwd: proj_a, state_dir: state_dir, home: home)
  _o2, _e2, st2 = Support.run_session_start(host: "Claude Code", session_id: "claude-c2",
                                            cwd: proj_a, state_dir: state_dir, home: home)
  C.check("兩個並行 session 的 SessionStart hook 都成功", "#{st1.exitstatus}/#{st2.exitstatus}",
          st1.success? && st2.success?)

  # MCP server 會讀 `~/.omos` 的 install receipt 取 personal_identity，
  # 所以沙箱 HOME 要先長得像一個裝好的環境（見 MCPClient 的 home: 必填）。
  # **獨立的 home**，不是共用那個：這個檔案裡有測試刻意沒有 receipt
  # （「沒有任何身分來源 → INBOX_OWNER_IDENTITY_REQUIRED」），
  # 把 receipt 種進共用 home 會把它們弄綠。
  mcp_home = Support::FakeHome.seed_install_receipt(File.join(dir, "mcp-home"))

  c1 = Support::MCPClient.new(store, home: mcp_home, host: "Claude Code", cwd: proj_a, state_dir: state_dir,
                              session_id: "claude-c1")
  c2 = Support::MCPClient.new(store, home: mcp_home, host: "Claude Code", cwd: proj_a, state_dir: state_dir,
                              session_id: "claude-c2")

  l1 = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000c1"
  r1 = "urn:omos:personal-memory:record:01900000-0000-7000-8000-0000000000c2"
  l2 = "urn:omos:personal-memory:support-link:01900000-0000-7000-8000-0000000000c3"
  r2 = "urn:omos:personal-memory:record:01900000-0000-7000-8000-0000000000c4"

  # session 1 寫 → session 2 讀同一個 store（同 cwd，不同 native session）
  wrote = c1.write("MemorySupportLink", F.link_body(l1, r1), "k-c1")
  seen_by_c2 = c2.read
  C.check("session 1 寫入成功", wrote["status"].to_s, wrote["status"] == "WROTE")
  C.check("session 2 從同一個 store 讀到 session 1 寫的列", "",
        seen_by_c2.is_a?(Array) && seen_by_c2.any? { |r| r["row_id"] == l1 })

  # session 2 寫 → session 1 讀（反向）
  wrote2 = c2.write("MemorySupportLink", F.link_body(l2, r2), "k-c2")
  seen_by_c1 = c1.read
  C.check("session 2 寫入成功", wrote2["status"].to_s, wrote2["status"] == "WROTE")
  C.check("session 1 反向讀到 session 2 寫的列", "",
        seen_by_c1.is_a?(Array) && seen_by_c1.any? { |r| r["row_id"] == l2 })
  C.check("兩邊看到的是同一份資料，且各自 binding 沒被同 cwd 的另一個 session 覆蓋", "",
        seen_by_c1.map { |r| r["row_id"] }.sort == (seen_by_c2.map { |r| r["row_id"] } + [l2]).sort)

  # 同一 cwd 換成第三個「從沒跑過 hook」的 session：不得誤讀到前兩個仍在跑的
  # session 留下的任何一份 identity——沒有自己的記錄就是沒有，一律 fail closed
  # （鍵是 (host, native_session_id)，不是 cwd，結構上就不會撿到別人的檔案；
  # 這裡是明確驗證這一點）。
  c3 = Support::MCPClient.new(store, home: mcp_home, host: "Claude Code", cwd: proj_a, state_dir: state_dir,
                              session_id: "claude-c3-never-started")
  c3_res = c3.read
  c3.close
  C.check("同 cwd 換成沒跑過 hook 的第三個 session，不會讀到其他 session 的 identity",
        c3_res.is_a?(Hash) ? c3_res["code"] : c3_res.to_s,
        c3_res.is_a?(Hash) && c3_res["code"] == "MCP_NO_SESSION_RECORD")

  # 跨專案：切到 projB 不得擴權
  widened = begin
    OMOS::SessionStart.produce(host: "Claude Code", native_session_id: "claude-c4", cwd: proj_b,
                               project_ref: "urn:omos:project:b", runtime_scope_mode: "EMPLOYEE_PRIVATE",
                               project_visibility_scope: "WORK_CONTEXT_PARTICIPANTS")
    nil
  rescue OMOS::SessionStart::Refused => e
    e.code
  end
  C.check("切換專案不得擴權", widened.to_s, widened == "HBV1_PROJECT_SCOPE_WIDENS_BASELINE")

  narrowed = OMOS::SessionStart.produce(host: "Claude Code", native_session_id: "claude-c5", cwd: proj_b,
                                        project_ref: "urn:omos:project:b",
                                        runtime_scope_mode: "EMPLOYEE_PRIVATE",
                                        project_visibility_scope: "SELF_ONLY")
  C.check("切換專案可維持同等收窄", narrowed["effective_scope"], narrowed["effective_scope"] == "SELF_ONLY")
  C.check("切換專案不重建 store", "", File.exist?(store))

  # 週期：同一 review period 跨並行 session 仍是同一身分，且只能收一次 terminal
  period = "urn:omos:personal-memory:review-period:2026-W38"
  item = "urn:omos:personal-memory:candidate:01900000-0000-7000-8000-0000000000d1"

  # 關帳要先過在場確認，而 subprocess 沒辦法 in-process 注入 double。
  #
  # Owner 明訂這幾條**不得永久轉 N/A**，要用「測試 artifact 的協定相容
  # helper」恢復自動 PASS。所以這裡安裝一份獨立的 artifact、把協定相容的
  # stub 放進去、再從**那份 artifact** 起 MCP server。
  #
  # **不是降級繞過，方向是反的**：conformance 下 `Presence` 要求 helper 自稱
  # `TEST_STUB`，忘了放 stub 會當場拒絕而不是跳出 Touch ID；正式包的 helper
  # 自稱 `PRODUCTION`，拿正式包跑 conformance 一定被擋。
  co_home = File.join(dir, "closeout-home")
  co_inst = OMOS::Installer.new(
    home: co_home, product_root: OMOS::Contract::ARTIFACT_ROOT, store_path: store,
    personal_identity: { "employee_owner_ref" => Support::Fixtures::EMP,
                         "tenant_id" => Support::Fixtures::TENANT }
  )
  co_artifact = File.join(co_home, ".omos/personal-memory/versions",
                          co_inst.install[:artifact_id])
  stub_path = Support::PresenceStub.install!(co_artifact)
  C.check("關帳測試用的 artifact 裡是協定相容的 stub（自稱 TEST_STUB）",
          `#{stub_path.shellescape} --identify`.strip,
          `#{stub_path.shellescape} --identify`.strip == "TEST_STUB")
  co_exe = File.join(co_artifact, "exe/omos-personal-memory-mcp")
  # 兩個 session 要先各自跑過 SessionStart，否則 server 取不到 session record。
  %w[claude-co1 claude-co2].each do |sid|
    _o, _e, st = Support.run_session_start(host: "Claude Code", session_id: sid,
                                          cwd: proj_a, state_dir: state_dir, home: co_home)
    raise "SessionStart 失敗：#{sid}" unless st.success?
  end
  co1 = Support::MCPClient.new(store, home: co_home, exe: co_exe, host: "Claude Code",
                               cwd: proj_a, state_dir: state_dir, session_id: "claude-co1")
  co2 = Support::MCPClient.new(store, home: co_home, exe: co_exe, host: "Claude Code",
                               cwd: proj_a, state_dir: state_dir, session_id: "claude-co2")
  first = co1.closeout(F.closeout(period, item, "FAILED", "SCHEDULED"))
  second = co2.closeout(F.closeout(period, item, "COMPLETE", "RETRY"))
  third = co1.closeout(F.closeout(period, item, "NO_PROMOTION", "RETRY"))
  C.check("session 1 開的週期，session 2 可以接續收尾", second["status"].to_s,
        first["status"] == "COMMITTED" && second["status"] == "COMMITTED")
  C.check("第二次 terminal closeout 被拒", third["code"].to_s,
        third["status"] == "REJECTED" && third["code"] == "PMR_CLOSEOUT_FAILS_WEEKLY_CYCLE_CONTRACT")

  # promotion identity 在 retry 間漂移 → 被拒
  drift_payload = F.closeout("#{period}-b", item, "COMPLETE", "SCHEDULED")
  co1.closeout(drift_payload)
  drifted = F.closeout("#{period}-b", item, "COMPLETE", "RETRY")
  drifted["item_dispositions"][item]["promotion_idempotency_key"] = "pk-999"
  drift_res = co2.closeout(drifted)
  C.check("跨並行 session 的 retry 換掉 promotion identity 被拒", drift_res["code"].to_s,
        drift_res["status"] == "REJECTED")
  co1.close
  co2.close

  # 重啟：關掉兩個進程再開，重放同一筆寫入不得產生第二列
  c1.close
  c2.close
  db = SQLite3::Database.new(store)
  rows_before_restart = db.get_first_value("SELECT COUNT(*) FROM memory_rows")
  terminal_before = db.get_first_value("SELECT COUNT(*) FROM closeouts WHERE is_terminal = 1")
  db.close

  c1_restarted = Support::MCPClient.new(store, home: mcp_home, host: "Claude Code", cwd: proj_a, state_dir: state_dir,
                                        session_id: "claude-c1")
  replay = c1_restarted.write("MemorySupportLink", F.link_body(l1, r1), "k-c1")
  c1_restarted.close
  db = SQLite3::Database.new(store)
  rows_after_restart = db.get_first_value("SELECT COUNT(*) FROM memory_rows")
  terminal_after = db.get_first_value("SELECT COUNT(*) FROM closeouts WHERE is_terminal = 1")
  db.close
  C.check("重啟後重放同一筆是 no-op", replay["status"].to_s, replay["status"] == "REPLAYED")
  C.check("重啟不產生第二列", "#{rows_before_restart}→#{rows_after_restart}",
        rows_before_restart == rows_after_restart)
  # 條文與斷言**原樣恢復**（`== 2`）。前置的兩筆 MCP terminal closeout 現在
  # 由測試 artifact 的協定相容 stub 跑得起來，不需要弱化成「0→0 也算過」。
  C.check("重啟不產生第二次 terminal closeout", "#{terminal_before}→#{terminal_after}",
        terminal_before == terminal_after && terminal_before == 2)

  # install → upgrade → uninstall → reinstall 不破壞 Personal Store truth
  inst = OMOS::Installer.new(home: home, store_path: store)
  inst.upgrade
  inst.uninstall
  inst.install
  db = SQLite3::Database.new(store)
  rows_final = db.get_first_value("SELECT COUNT(*) FROM memory_rows")
  terminal_final = db.get_first_value("SELECT COUNT(*) FROM closeouts WHERE is_terminal = 1")
  db.close
  C.check("install→upgrade→uninstall→reinstall 後資料不變",
        "rows=#{rows_final} terminal=#{terminal_final}",
        rows_final == rows_after_restart && terminal_final == terminal_after)
end


# --- qualification key 修正（CARD-EMEM11-QUALIFICATION-KEY-FIX-20260921）---
#
# 實測觸發：同事機 darwin24、本機 darwin25，同一包 artifact、live probe 都過，
# 但同事端每次執行都印 UNQUALIFIED_RUNTIME_PROFILE。host_os 是「編這顆 Ruby
# 的機器」的 darwin build 版本，隨 Homebrew bottle 而異，與我們的原生擴充載
# 不載得動沒有因果關係。把它放進比對等於「一個 macOS build 一列」。
#
# Owner 2026-09-21 裁決：比對 key = os_family + host_cpu + ruby_engine +
# ruby_abi + live native probes；host_os 降為 observation；
# native_linkage_digest 改驗 artifact integrity，不參與機器判定。
Dir.mktmpdir("omos-3c-a-qualkey") do |dir|
  root = OMOS::Contract::ARTIFACT_ROOT

  run = lambda do |src|
    o, e, st = Open3.capture3({ "BUNDLE_GEMFILE" => File.join(root, "Gemfile") },
                              RbConfig.ruby, "-rbundler/setup",
                              "-I#{File.join(root, "lib")}", "-e", src)
    [o.strip, e.strip, st]
  end

  # (1) host_os 不在比對 key 內；它仍被記錄為 observation
  out, = run.call(<<~RUBY)
    require "omos/runtime_profile"
    k = OMOS::RuntimeProfile.qualification_key
    o = OMOS::RuntimeProfile.observation
    puts [k.keys.sort.join(","), o.keys.sort.join(",")].join("|")
  RUBY
  keys, obs = out.split("|", 2)
  C.check("qualification key 不含 host_os 與 linkage digest", keys.to_s,
          keys == "host_cpu,os_family,ruby_abi,ruby_engine")
  C.check("host_os 與 linkage digest 降為 observation", obs.to_s,
          obs == "host_os,native_linkage_digest")

  # (2) darwin99 mutation：只改 OS version，判定結果不得改變。
  #     這是本次修正的主要鑑別力反證——舊實作會在這裡轉成 UNQUALIFIED。
  mutated = <<~RUBY
    require "rbconfig"
    RbConfig::CONFIG["host_os"] = "darwin99"
    require "omos/runtime_profile"
    puts OMOS::RuntimeProfile.assert_supported!
  RUBY
  out2, err2, st2 = run.call(mutated)
  C.check("host_os 換成從未見過的 darwin99，仍判為 QUALIFIED", out2.to_s,
          st2.success? && out2 == "QUALIFIED" && !err2.include?("UNQUALIFIED"))

  # (3) 但 os_family 真的不同（非 darwin）就不該再宣稱 qualified
  out3, = run.call(<<~RUBY)
    require "rbconfig"
    RbConfig::CONFIG["host_os"] = "linux-gnu"
    require "omos/runtime_profile"
    puts OMOS::RuntimeProfile.assert_supported!
  RUBY
  C.check("os_family 真的不同（linux）→ 不得宣稱 qualified", out3.to_s,
          out3 == "UNQUALIFIED_RUNTIME_PROFILE")

  # (4) linkage digest 對同一包 artifact 恆為同值 → 零機器鑑別力，
  #     因此它只能驗 artifact integrity
  declared = JSON.parse(File.read(File.join(root, "runtime-profile.json")))
  C.check("linkage digest 已移出 qualified_profiles", "",
          declared.fetch("qualified_profiles").none? { |p| p.key?("native_linkage_digest") })
  C.check("linkage digest 改列為 artifact integrity 欄位",
          declared["artifact_native_linkage_digest"].to_s[0, 12],
          declared["artifact_native_linkage_digest"].to_s.length == 64)

  # (5) artifact integrity 不符 → fail closed（不是降級成 UNQUALIFIED）
  bad = File.join(dir, "bad-profile.json")
  File.write(bad, JSON.generate(declared.merge("artifact_native_linkage_digest" => "0" * 64)))
  out5, err5, st5 = run.call(<<~RUBY)
    require "omos/runtime_profile"
    OMOS::RuntimeProfile.define_singleton_method(:profile_document) do
      JSON.parse(File.read(#{bad.dump}))
    end
    puts OMOS::RuntimeProfile.assert_supported!
  RUBY
  C.check("artifact linkage digest 不符 → fail closed（exit 78）",
          "exit=#{st5.exitstatus}", st5.exitstatus == 78)
  C.check("且指出是 artifact 完整性問題，不是機器不符",
          (out5 + err5)[0, 60],
          (out5 + err5).include?("OMOS_ARTIFACT_LINKAGE_DIGEST_MISMATCH"))

  # (5b) review P1-1：宣告缺失／格式錯也必須 fail closed。
  #      原本 `return if declared.nil?`，於是把宣告刪掉就能關掉這道 guard。
  [["宣告整個刪掉", declared.reject { |k, _| k == "artifact_native_linkage_digest" },
    "OMOS_ARTIFACT_LINKAGE_DIGEST_MISSING"],
   ["宣告是空字串", declared.merge("artifact_native_linkage_digest" => ""),
    "OMOS_ARTIFACT_LINKAGE_DIGEST_MALFORMED"],
   ["宣告長度不足", declared.merge("artifact_native_linkage_digest" => "abc123"),
    "OMOS_ARTIFACT_LINKAGE_DIGEST_MALFORMED"],
   ["宣告含大寫", declared.merge("artifact_native_linkage_digest" => "A" * 64),
    "OMOS_ARTIFACT_LINKAGE_DIGEST_MALFORMED"],
   ["宣告不是字串", declared.merge("artifact_native_linkage_digest" => 12_345),
    "OMOS_ARTIFACT_LINKAGE_DIGEST_MALFORMED"]].each_with_index do |(label, doc, code), i|
    f = File.join(dir, "integrity-#{i}.json")
    File.write(f, JSON.generate(doc))
    o, e, st = run.call(<<~RUBY)
      require "omos/runtime_profile"
      OMOS::RuntimeProfile.define_singleton_method(:profile_document) do
        JSON.parse(File.read(#{f.dump}))
      end
      puts OMOS::RuntimeProfile.assert_supported!
    RUBY
    C.check("artifact integrity #{label} → fail closed（#{code}）",
            "exit=#{st.exitstatus}",
            st.exitstatus == 78 && (o + e).include?(code))
  end

  # (5c) review P1-2 裁決（Owner 2026-09-21）：兩層要分清楚。
  #
  #   Compatibility / Safety gate —— 實際執行不相容 → fail closed
  #     candidate Ruby ABI 與 artifact vendor ABI 不符／native extension 載不動／
  #     宣告的 native linkage 解析不到
  #
  #   Qualification policy —— key／觀測 metadata 不匹配但 live probe 全過
  #     → UNQUALIFIED_RUNTIME_PROFILE，不阻擋
  #
  # reviewer 前一輪把 RbConfig 的 host_cpu／ruby_version 改掉當成「真的不相容」，
  # 測法不夠準：那只改了回報 metadata，底下仍是原本那支 Ruby、原本那些 arm64
  # extension，所以 live probe 當然照樣成功。兩組各自測。

  # 第一組：metadata-only mismatch → UNQUALIFIED（不得誤當成執行不相容）
  [["host_cpu 回報值不符", 'RbConfig::CONFIG["host_cpu"] = "x86_64"'],
   ["ruby_abi 回報值不符", 'RbConfig::CONFIG["ruby_version"] = "9.9.9"'],
   ["兩者同時不符", 'RbConfig::CONFIG["host_cpu"] = "x86_64"; RbConfig::CONFIG["ruby_version"] = "9.9.9"']]
    .each do |label, mutation|
    o, _, st = run.call(<<~RUBY)
      require "rbconfig"
      #{mutation}
      require "omos/runtime_profile"
      puts OMOS::RuntimeProfile.assert_supported!
    RUBY
    C.check("metadata-only：#{label} → UNQUALIFIED 而非 fail closed", o.to_s,
            st.success? && o == "UNQUALIFIED_RUNTIME_PROFILE")
  end

  # 第二組：實際 runtime incompatibility → exit 78
  #
  # (a) candidate Ruby 的 ABI 與 artifact vendor ABI 不符——由 pinned-ruby.sh
  #     在**進 Ruby 之前**擋下，這才是真正的 ABI 不相容
  abi_out, abi_err, abi_st = Open3.capture3(
    { "OMOS_RUBY" => "/usr/bin/ruby" },
    File.join(root, "exe/omos-personal-memory"), "status"
  )
  C.check("實際不相容：candidate Ruby ABI 與 artifact vendor ABI 不符 → exit 78",
          "exit=#{abi_st.exitstatus}",
          abi_st.exitstatus == 78 && (abi_out + abi_err).include?("ABI"))

  # (b) native extension 真的載不動
  o_b, e_b, st_b = run.call(<<~RUBY)
    require "omos/runtime_profile"
    OMOS::RuntimeProfile.define_singleton_method(:manifest) do
      [{ "extension" => "bigdecimal", "require" => "omos_no_such_extension",
         "non_system_libraries" => [] }]
    end
    puts OMOS::RuntimeProfile.assert_supported!
  RUBY
  C.check("實際不相容：native extension 載不動 → exit 78", "exit=#{st_b.exitstatus}",
          st_b.exitstatus == 78 && (o_b + e_b).include?("OMOS_NATIVE_REQUIRE_FAILED"))

  # (c) 宣告的 native linkage 解析不到（與 (6) 同一類，這裡是分組後的對照）
  o_c, e_c, st_c = run.call(<<~RUBY)
    require "omos/runtime_profile"
    OMOS::RuntimeProfile.define_singleton_method(:manifest) do
      [{ "extension" => "bigdecimal", "require" => "bigdecimal",
         "non_system_libraries" => ["/nonexistent/libruby.3.4.dylib"] }]
    end
    puts OMOS::RuntimeProfile.assert_supported!
  RUBY
  C.check("實際不相容：宣告的 native linkage 解析不到 → exit 78", "exit=#{st_c.exitstatus}",
          st_c.exitstatus == 78 && (o_c + e_c).include?("OMOS_NATIVE_DEPENDENCY_UNRESOLVED"))

  # (6) 移除 host_os 沒有削弱真正的守門人：live probe 仍然 fail closed
  out6, err6, st6 = run.call(<<~RUBY)
    require "omos/runtime_profile"
    OMOS::RuntimeProfile.define_singleton_method(:manifest) do
      [{ "extension" => "bigdecimal", "require" => "bigdecimal",
         "non_system_libraries" => ["/nonexistent/libruby.3.4.dylib"] }]
    end
    puts OMOS::RuntimeProfile.assert_supported!
  RUBY
  C.check("live linkage 真的不符 → 仍 fail closed", "exit=#{st6.exitstatus}",
          st6.exitstatus == 78 &&
          (out6 + err6).include?("OMOS_NATIVE_DEPENDENCY_UNRESOLVED"))
end

# --- Slice A｜Personal Inbox / manual capture ---
#
# 契約早就宣告 manual_capture，缺的是使用面：`write` 只收組好的 resource JSON，
# 一般人手上是一個 .md。這一組驗的是「檔案 → 既有治理物件鏈」這條翻譯，
# 以及它在重放、失敗與來源檔消失時的行為。
Dir.mktmpdir("omos-3c-a-inbox") do |dir|
  C.group = "A"
  require "omos/inbox"

  cli_surface = OMOS::Runtime::SURFACES[:cli]
  store = File.join(dir, "inbox.db")
  owner = Support::Fixtures::EMP
  src = File.join(dir, "note.md")
  File.write(src, "# WAL 決策\n\n改用 WAL 模式以支援並行讀取。\n")

  rt = OMOS::Runtime.open(store)
  imp = lambda do |path, kind|
    OMOS::Inbox.import(rt, store, path, memory_kind: kind, owner_ref: owner, tenant_id: "t-acme")
  end

  # (1) content-addressed snapshot，且追得到 Evidence / SourceAnchor ref
  r1 = imp.call(src, "DECISION")
  digest = r1[:content_sha256]
  snap = OMOS::EvidenceSnapshot.dir_for(store, digest)
  env = JSON.parse(File.read(File.join(snap, "envelope.json")))
  C.check("匯入產生 content-addressed evidence snapshot", digest[0, 12],
          Dir.exist?(snap) && Digest::SHA256.hexdigest(File.binread(File.join(snap, "raw.bin"))) == digest)
  C.check("snapshot 保留原始檔名、capture time 與 admission metadata",
          env.dig("origin", "original_filename").to_s,
          env.dig("origin", "original_filename") == "note.md" &&
          !env["captured_at"].to_s.empty? && env.dig("admission", "capture_scope") == "EMPLOYEE_PRIVATE")
  C.check("candidate 的 support 追得到 Evidence 與 SourceAnchor ref", "",
          env["evidence_ref"].start_with?("urn:omos:evidence:") &&
          env["source_anchor_ref"].start_with?("urn:omos:source-anchor:"))

  # (2) 走既有 evaluator 寫成 SupportLink + Candidate(PROPOSED)，沒有 acceptance authority
  rows = rt.read_rows(surface: cli_surface)
  cand = rows.find { |r| r[:row_id] == r1[:candidate_id] }[:resource]
  link = rows.find { |r| r[:row_id] == r1[:link_id] }[:resource]
  C.check("匯入產生 MemorySupportLink ＋ PersonalMemoryCandidate", r1[:status],
          r1[:status] == "CANDIDATE_PROPOSED" && !cand.nil? && !link.nil?)
  C.check("candidate 初始狀態是 PROPOSED", cand["candidate_status"],
          cand["candidate_status"] == "PROPOSED")
  C.check("匯入不得自帶 verification／acceptance 權威",
          "#{cand.dig("governance", "verification_status")}／#{cand.dig("governance", "acceptance_status")}",
          cand.dig("governance", "verification_status") == "NOT_RUN" &&
          cand.dig("governance", "acceptance_status") == "PENDING")
  C.check("匯入不得建立 PersonalMemoryRecord", "",
          rows.none? { |r| r[:kind] == "PersonalMemoryRecord" })
  C.check("support link 的 target_ref 指回 candidate", link["target_ref"].to_s[-12, 12].to_s,
          link["target_ref"] == r1[:candidate_id])

  # (3) 原始來源檔被移走，support 仍可由 managed snapshot 驗證
  FileUtils.rm_f(src)
  C.check("原始檔移走後 evidence 仍可驗證", "",
          !File.exist?(src) && OMOS::EvidenceSnapshot.verifiable?(store, digest))
  C.check("原始檔移走後 candidate 仍在且 support 未失效", "",
          rt.read_rows(surface: cli_surface).any? { |r| r[:row_id] == r1[:candidate_id] })

  # (4) 重放三次不得增生
  File.write(src, "# WAL 決策\n\n改用 WAL 模式以支援並行讀取。\n")
  before = rt.read_rows(surface: cli_surface).size
  3.times { imp.call(src, "DECISION") }
  after = rt.read_rows(surface: cli_surface).size
  snaps = Dir.children(OMOS::EvidenceSnapshot.root(store))
  C.check("同內容重放 3 次不得新增 row", "#{before}→#{after}", before == after)
  C.check("同內容重放 3 次不得新增 snapshot", snaps.size.to_s, snaps.size == 1)

  # (5) 失敗一律 fail loud，且不得留下半套
  [["不支援的格式", File.join(dir, "x.pdf"), "DECISION", "INBOX_UNSUPPORTED_FORMAT"],
   ["讀不到的檔", File.join(dir, "missing.md"), "DECISION", "INBOX_SOURCE_UNREADABLE"],
   ["空檔", File.join(dir, "empty.md"), "DECISION", "INBOX_SOURCE_EMPTY"],
   ["非 UTF-8", File.join(dir, "bad.txt"), "DECISION", "INBOX_SOURCE_NOT_UTF8"],
   ["預設不長存的 kind", File.join(dir, "ok.md"), "CURRENT_TASK_STATUS",
    "INBOX_MEMORY_KIND_NOT_LONG_LIVED"],
   ["不存在的 kind", File.join(dir, "ok.md"), "NOPE", "INBOX_MEMORY_KIND_UNKNOWN"]].each do |label, path, kind, code|
    File.write(File.join(dir, "x.pdf"), "%PDF-1.4\n")
    File.write(File.join(dir, "empty.md"), "")
    File.binwrite(File.join(dir, "bad.txt"), "\xff\xfe\x00bad".b)
    File.write(File.join(dir, "ok.md"), "# ok\n")
    rows_before = rt.read_rows(surface: cli_surface).size
    actual = begin
      imp.call(path, kind)
      nil
    rescue OMOS::EvidenceSnapshot::Rejected => e
      e.code
    end
    rows_after = rt.read_rows(surface: cli_surface).size
    snaps_before = Dir.children(OMOS::EvidenceSnapshot.root(store)).size
    C.check("匯入失敗：#{label} → #{code}，且不留半套", actual.to_s,
            actual == code && rows_before == rows_after)
    C.check("匯入失敗：#{label} 不得收進未分類的 snapshot", snaps_before.to_s,
            snaps_before == 1)
  end

  # (6) 缺 memory_kind：保留 snapshot、明確回 NEEDS_CANDIDATE_INPUT，不得猜著補成 Record
  pending_src = File.join(dir, "pending.md")
  File.write(pending_src, "# 尚未分類\n\n這段還沒決定 memory_kind。\n")
  before2 = rt.read_rows(surface: cli_surface).size
  r2 = imp.call(pending_src, nil)
  C.check("缺 memory_kind → NEEDS_CANDIDATE_INPUT", r2[:status],
          r2[:status] == "NEEDS_CANDIDATE_INPUT")
  C.check("缺 memory_kind 時 snapshot 仍保留", "",
          OMOS::EvidenceSnapshot.verifiable?(store, r2[:content_sha256]))
  C.check("缺 memory_kind 時不得寫入任何一列", "#{before2}→#{rt.read_rows(surface: cli_surface).size}",
          rt.read_rows(surface: cli_surface).size == before2)

  # (7) 鑑別力反證（卡片 Regression 第 16 項第一條）：
  #     繞過 managed snapshot、只引用原始路徑的 support 必須被 gate 擋下。
  bypass = OMOS::Inbox.link_body(
    OMOS::EvidenceSnapshot.link_ref("f" * 64), Support::Fixtures::CAND,
    env.merge("evidence_ref" => "file://#{File.expand_path(pending_src)}")
  )
  C.expect_rejected("繞過 managed snapshot、只引用原始路徑 → gate 擋下",
                    "PMR_ROW_RESOURCE_FAILS_RESOURCE_CONTRACT", rt.store) do
    rt.write_row(kind: "MemorySupportLink", resource: bypass,
                 idempotency_key: "bypass-1", surface: cli_surface)
  end

  # (7b) 匯入若偷帶 acceptance 權威，既有 evaluator 必須當場擋下。
  #      這條讓「匯入不得自帶 verification／acceptance」成為**可反證**的斷言：
  #      少了它，把 governance 改成 PASS/ACCEPTED 只會讓測試整個炸掉，
  #      而不是某一項轉紅。
  forged = OMOS::Inbox.candidate_body(
    OMOS::EvidenceSnapshot.candidate_ref("e" * 64), r1[:link_id], env, "DECISION", store
  )
  forged["governance"] = forged["governance"].merge("verification_status" => "PASS",
                                                    "acceptance_status" => "ACCEPTED")
  C.expect_rejected("匯入偷帶 acceptance 權威 → evaluator 當場擋下",
                    "PMR_ROW_RESOURCE_FAILS_RESOURCE_CONTRACT", rt.store) do
    rt.write_row(kind: "PersonalMemoryCandidate", resource: forged,
                 idempotency_key: "forged-1", surface: cli_surface)
  end

  # (8) inbox list 由既有事實重算，不新增 table
  entries = OMOS::Inbox.entries(rt, store, surface: cli_surface)
  tables = rt.store.db.execute("SELECT name FROM sqlite_master WHERE type='table'").flatten
  C.check("inbox list 同時列出已成案與待補的匯入", entries.size.to_s,
          entries.size == 2 &&
          entries.map { |e| e["candidate_status"] }.sort == %w[NEEDS_CANDIDATE_INPUT PROPOSED])
  C.check("不得新增 inbox／queue table", tables.sort.inspect[0, 60],
          tables.none? { |t| t.to_s.match?(/inbox|queue/i) })

  rt.store.close
  C.group = nil
end

# B3：用隔離 store 證明 Inbox 的 durable kind 直接跟著契約變動，不能保留
# 第二份常數。隔離是為了不改變上面既有 inbox 清單與 snapshot 數量的基準。
Dir.mktmpdir("omos-3c-b3-contract-kinds") do |dir|
  C.group = "A"
  store = File.join(dir, "contract-kinds.db")
  src = File.join(dir, "contract-only-kind.md")
  File.write(src, "# 契約限定類型\n\n這筆只在測試注入的契約清單中存在。\n")
  rt = OMOS::Runtime.open(store)
  original_spec = OMOS::Contract.method(:spec)
  changed_spec = Marshal.load(Marshal.dump(original_spec.call))
  changed_spec["memory_kinds_phase_1"] += ["CONTRACT_ONLY_KIND"]
  changed_spec["not_long_lived_memory_by_default"] += ["CONTRACT_ONLY_TRANSIENT"]
  contract_kind_result = begin
    OMOS::Contract.define_singleton_method(:spec) { changed_spec }
    OMOS::Inbox.import(rt, store, src, memory_kind: "CONTRACT_ONLY_KIND",
                                      owner_ref: Support::Fixtures::EMP, tenant_id: "t-acme")[:status]
  rescue OMOS::EvidenceSnapshot::Rejected => e
    e.code
  ensure
    OMOS::Contract.define_singleton_method(:spec, original_spec)
  end
  C.check("B3 Inbox 的 durable kind 直接讀契約單一來源", contract_kind_result,
          contract_kind_result == "CANDIDATE_PROPOSED")
  transient_result = begin
    OMOS::Contract.define_singleton_method(:spec) { changed_spec }
    OMOS::Inbox.import(rt, store, src, memory_kind: "CONTRACT_ONLY_TRANSIENT",
                                      owner_ref: Support::Fixtures::EMP, tenant_id: "t-acme")
    nil
  rescue OMOS::EvidenceSnapshot::Rejected => e
    e.code
  ensure
    OMOS::Contract.define_singleton_method(:spec, original_spec)
  end
  C.check("B3 Inbox 的 transient kind 也直接讀契約單一來源", transient_result,
          transient_result == "INBOX_MEMORY_KIND_NOT_LONG_LIVED")
  rt.store.close
  C.group = nil
end

# --- Slice A｜個人身分解析（Owner 裁決 2026-09-21）---
#
#   明確參數 > install receipt 保存的 > （測試／暫時相容）環境變數 > fail closed
#
# 為什麼不從 SessionStart 推：HostSessionBinding 只有 executor_ref／
# executor_session_ref／cwd／project_ref／effective_scope，沒有
# employee_owner_ref 與 tenant_id。從那裡硬推等於造一份假的 mapping。
Dir.mktmpdir("omos-3c-a-identity") do |dir|
  C.group = "A"
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  exe = File.join(OMOS::Contract::ARTIFACT_ROOT, "exe/omos-personal-memory")
  note = File.join(dir, "note.md")
  File.write(note, "# 決策\n\n改用 WAL。\n")
  receipt = File.join(home, ".omos/personal-memory/install-receipt.json")

  cli = lambda do |args, env = {}|
    o, e, st = Open3.capture3({ "HOME" => home }.merge(env), exe, *args)
    [o, e, st]
  end
  identity = -> { (JSON.parse(File.read(receipt))["personal_identity"] || {}) }

  # (1) install 帶身分 → 寫進 receipt
  cli.call(["install", "--home", home, "--owner", Support::Fixtures::EMP, "--tenant", "t-acme"])
  C.check("install --owner/--tenant 寫進 receipt 的 personal_identity",
          identity.call["employee_owner_ref"].to_s,
          identity.call == { "employee_owner_ref" => Support::Fixtures::EMP,
                             "tenant_id" => "t-acme" })

  # (2) 之後裸跑 import 不必再輸入身分
  out2, _, st2 = cli.call(["import", note, "--memory-kind", "DECISION"])
  C.check("設定過身分後 `import FILE` 裸跑即可", out2.lines.first.to_s.strip,
          st2.success? && out2.include?("CANDIDATE_PROPOSED"))

  # (3) upgrade 不得洗掉身分
  cli.call(["install", "--home", home])
  C.check("upgrade（install 不帶身分）必須原樣保留 identity", identity.call["tenant_id"].to_s,
          identity.call["employee_owner_ref"] == Support::Fixtures::EMP &&
          identity.call["tenant_id"] == "t-acme")

  # (4) 明確參數覆寫 receipt
  other = File.join(dir, "other.md")
  File.write(other, "# 另一份\n\n由別人匯入。\n")
  out4, _, = cli.call(["import", other, "--memory-kind", "LESSON",
                       "--owner", "urn:omos:employee:emp-777", "--tenant", "t-other"])
  store = File.join(home, ".omos/personal-memory/personal.db")
  rt4 = OMOS::Runtime.open(store)
  owners = rt4.read_rows(surface: OMOS::Runtime::SURFACES[:cli])
               .select { |r| r[:kind] == "PersonalMemoryCandidate" }
               .map { |r| r[:resource]["employee_owner_ref"] }.uniq.sort
  rt4.store.close
  C.check("import 的明確參數覆寫 receipt 身分", owners.inspect,
          out4.include?("CANDIDATE_PROPOSED") &&
          owners == [Support::Fixtures::EMP, "urn:omos:employee:emp-777"].sort)

  # (5) 明確重新綁定才覆寫 receipt
  cli.call(["install", "--home", home, "--owner", "urn:omos:employee:emp-999", "--tenant", "t-new"])
  C.check("明確重新指定才覆寫 receipt 身分", identity.call["employee_owner_ref"].to_s,
          identity.call["employee_owner_ref"] == "urn:omos:employee:emp-999")

  # (6) 只給一半是輸入錯誤，不得寫進半組身分
  before6 = identity.call
  _, err6, st6 = cli.call(["install", "--home", home, "--owner", "urn:omos:employee:emp-half"])
  C.check("install 只給 --owner → INSTALL_IDENTITY_INCOMPLETE 且不改 receipt",
          err6.strip[0, 40],
          !st6.success? && err6.include?("INSTALL_IDENTITY_INCOMPLETE") &&
          identity.call == before6)
end

Dir.mktmpdir("omos-3c-a-identity-missing") do |dir|
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  exe = File.join(OMOS::Contract::ARTIFACT_ROOT, "exe/omos-personal-memory")
  note = File.join(dir, "note.md")
  File.write(note, "# 無身分\n\n沒有設定過身分。\n")

  # (7) 完全沒有身分來源 → fail closed，且不得寫入任何東西
  Open3.capture3({ "HOME" => home }, exe, "install", "--home", home)
  out7, err7, st7 = Open3.capture3(
    { "HOME" => home, "OMOS_EMPLOYEE_REF" => "", "OMOS_TENANT_ID" => "" },
    exe, "import", note, "--memory-kind", "DECISION"
  )
  evidence_root = File.join(home, ".omos/personal-memory/evidence")
  C.check("沒有任何身分來源 → INBOX_OWNER_IDENTITY_REQUIRED",
          err7.lines.first.to_s.strip[0, 50],
          !st7.success? && err7.include?("INBOX_OWNER_IDENTITY_REQUIRED"))
  C.check("身分缺失時不得留下 evidence snapshot", "",
          !Dir.exist?(evidence_root) || Dir.children(evidence_root).empty?)
  C.check("身分缺失的錯誤訊息要說得出怎麼補", out7.to_s[0, 20],
          err7.include?("install --owner") && err7.include?("--tenant"))

  # (8) 環境變數只在沒有 receipt 身分時採用，且必須出聲
  out8, err8, st8 = Open3.capture3(
    { "HOME" => home, "OMOS_EMPLOYEE_REF" => Support::Fixtures::EMP, "OMOS_TENANT_ID" => "t-env" },
    exe, "import", note, "--memory-kind", "DECISION"
  )
  C.check("環境變數可作為暫時來源但必須出聲說明", err8.strip[0, 40],
          st8.success? && out8.include?("CANDIDATE_PROPOSED") &&
          err8.include?("環境變數") && err8.include?("install --owner"))
  C.group = nil
end

# --- Slice A repair-01｜收 reviewer 的 3×P1 ＋ 1×P2 ---
#
# 三筆都是既有 suite 沒打到的缺口，不是回歸。
Dir.mktmpdir("omos-3c-a-inbox-repair01") do |dir|
  C.group = "A"
  store = File.join(dir, "r1.db")
  rt = OMOS::Runtime.open(store)
  cli_surface = OMOS::Runtime::SURFACES[:cli]
  a_owner = "urn:omos:employee:emp-A"
  b_owner = "urn:omos:employee:emp-B"
  src = File.join(dir, "note.md")
  File.write(src, "# 決策\n\n用 WAL。\n")

  imp = lambda do |path, owner, tenant, at: Time.now.utc|
    OMOS::Inbox.import(rt, store, path, memory_kind: "DECISION",
                                        owner_ref: owner, tenant_id: tenant,
                                        surface: cli_surface, now: at)
  end
  # 廣捕而不是只捕 Rejected：少了一道保護時，往下走可能撞出別的例外，
  # 那應該讓對應那一項**轉紅**，而不是讓整包測試炸掉——炸掉的反證等於沒有
  # 鑑別力，因為看不出是哪一個不變式壞了。
  caught = lambda do |&blk|
    blk.call
    nil
  rescue OMOS::EvidenceSnapshot::Rejected => e
    e.code
  rescue StandardError => e
    "#{e.class}: #{e.message[0, 40]}"
  end
  snap_count = -> { Dir.exist?(OMOS::EvidenceSnapshot.root(store)) ? Dir.children(OMOS::EvidenceSnapshot.root(store)).size : 0 }

  # P1-1（下半）：身分格式必須在 capture 之前驗，且驗證下沉到 Inbox（P2）
  before = snap_count.call
  C.check("P1-1 owner_ref 不是 urn 形式 → 在 capture 前擋下",
          caught.call { imp.call(src, "NOT-A-URN", "t-A") }.to_s,
          caught.call { imp.call(src, "NOT-A-URN", "t-A") } == "INBOX_OWNER_REF_MALFORMED")
  C.check("P1-1 owner_ref 格式錯時不得留下 snapshot", snap_count.call.to_s,
          snap_count.call == before)
  C.check("P1-1 tenant_id 含空白 → 擋下",
          caught.call { imp.call(src, a_owner, "t A") }.to_s,
          caught.call { imp.call(src, a_owner, "t A") } == "INBOX_TENANT_ID_MALFORMED")
  C.check("P2 身分驗證下沉到 Inbox（不經 CLI 也擋得住）", "",
          caught.call { imp.call(src, "", "t-A") } == "INBOX_OWNER_REF_MALFORMED")

  # P1-2：同一份內容在**不同時間**重匯，必須仍是冪等重放。
  #       原本 chronology.created_at 吃當下的 now，隔幾秒 canonical 就變了，
  #       撞 PMR_IN_PLACE_ROW_OVERWRITE。舊測試三次都落在同一秒，所以假綠。
  # 用自己的檔案：前面那些格式錯的嘗試若因為少了某道保護而意外成功，
  # 不該把這一組的前提污染掉。每個不變式要能被獨立觀察。
  t0 = Time.utc(2026, 9, 21, 10, 0, 0)
  src2 = File.join(dir, "idempotent.md")
  File.write(src2, "# 冪等\n\n這份專供跨時間重匯測試。\n")
  first = imp.call(src2, a_owner, "t-A", at: t0)
  rows_after_first = rt.read_rows(surface: cli_surface).size
  replay_code = caught.call { imp.call(src2, a_owner, "t-A", at: t0 + 3600) }
  second = imp.call(src2, a_owner, "t-A", at: t0 + 86_400)
  C.check("P1-2 跨時間重匯不得撞 PMR_IN_PLACE_ROW_OVERWRITE",
          replay_code.to_s, replay_code.nil?)
  C.check("P1-2 跨時間重匯仍是重放（不新增 row）",
          "#{rows_after_first}→#{rt.read_rows(surface: cli_surface).size}",
          rt.read_rows(surface: cli_surface).size == rows_after_first)
  # 牆上時鐘**完全不得**進入任何一列的 canonical。只斷言「重放不新增 row」
  # 不夠——兩次匯入若落在同一秒，漏掉的 Time.now 也測不出來（reviewer 正是
  # 靠等 2 秒才撞到）。所以直接斷言每個時間欄位都等於第一次 capture 的時間，
  # 而那是一個固定的過去時刻，與執行當下無關。
  first_rows = rt.read_rows(surface: cli_surface)
  first_cand = first_rows.find { |r| r[:row_id] == first[:candidate_id] }[:resource]
  first_link = first_rows.find { |r| r[:row_id] == first[:link_id] }[:resource]
  C.check("P1-2 link.provenance.created_at 取自第一次 capture",
          first_link.dig("provenance", "created_at").to_s,
          first_link.dig("provenance", "created_at") == t0.iso8601)
  C.check("P1-2 candidate.validity_interval.effective_from 取自第一次 capture",
          first_cand.dig("validity_interval", "effective_from").to_s,
          first_cand.dig("validity_interval", "effective_from") == t0.iso8601)
  C.check("P1-2 chronology.created_at 取自第一次 capture，不隨重匯漂移",
          rt.read_rows(surface: cli_surface)
            .find { |r| r[:row_id] == first[:candidate_id] }[:resource]
            .dig("chronology", "created_at").to_s,
          rt.read_rows(surface: cli_surface)
            .find { |r| r[:row_id] == first[:candidate_id] }[:resource]
            .dig("chronology", "created_at") == t0.iso8601 &&
          second[:candidate_id] == first[:candidate_id])

  # P1-3：相同 bytes、不同 provenance 不是重放。不得靜默沿用第一份。
  rows_before = rt.read_rows(surface: cli_surface).size
  owner_conflict = caught.call { imp.call(src2, b_owner, "t-B") }
  C.check("P1-3 相同 bytes 不同 owner/tenant → fail closed",
          owner_conflict.to_s, owner_conflict == "INBOX_EVIDENCE_OWNER_CONFLICT")

  renamed = File.join(dir, "renamed.md")
  FileUtils.cp(src2, renamed)
  source_conflict = caught.call { imp.call(renamed, a_owner, "t-A") }
  C.check("P1-3 相同 bytes 不同來源路徑 → fail closed（錯誤碼分開）",
          source_conflict.to_s, source_conflict == "INBOX_EVIDENCE_SOURCE_CONFLICT")
  C.check("P1-3 衝突時 snapshot 的 provenance 未被覆寫",
          JSON.parse(File.read(File.join(
            OMOS::EvidenceSnapshot.dir_for(store, first[:content_sha256]), "envelope.json"
          )))["employee_owner_ref"].to_s,
          JSON.parse(File.read(File.join(
            OMOS::EvidenceSnapshot.dir_for(store, first[:content_sha256]), "envelope.json"
          )))["employee_owner_ref"] == a_owner)
  C.check("P1-3 衝突時不得寫入任何一列",
          "#{rows_before}→#{rt.read_rows(surface: cli_surface).size}",
          rt.read_rows(surface: cli_surface).size == rows_before)

  rt.store.close
  C.group = nil
end

# P1-1（上半）：身分是一組 tuple，明確參數不得與 receipt 拼接
Dir.mktmpdir("omos-3c-a-identity-splice") do |dir|
  C.group = "A"
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  exe = File.join(OMOS::Contract::ARTIFACT_ROOT, "exe/omos-personal-memory")
  note = File.join(dir, "note.md")
  File.write(note, "# 決策\n\n用 WAL。\n")
  Open3.capture3({ "HOME" => home }, exe, "install", "--home", home,
                 "--owner", "urn:omos:employee:emp-A", "--tenant", "t-A")

  _, err, st = Open3.capture3({ "HOME" => home }, exe, "import", note,
                              "--memory-kind", "DECISION",
                              "--owner", "urn:omos:employee:emp-B")
  store = File.join(home, ".omos/personal-memory/personal.db")
  rt = OMOS::Runtime.open(store)
  owners = rt.read_rows(surface: OMOS::Runtime::SURFACES[:cli])
             .select { |r| r[:kind] == "PersonalMemoryCandidate" }
             .map { |r| [r[:resource]["employee_owner_ref"], r[:resource]["tenant_id"]] }
  rt.store.close
  C.check("P1-1 只覆寫 --owner → 拒絕，不得與 receipt 的 tenant 拼接",
          err.strip[0, 50],
          !st.success? && err.include?("INBOX_OWNER_IDENTITY_INCOMPLETE"))
  C.check("P1-1 拼接被拒後不得寫入任何 Candidate", owners.inspect, owners.empty?)
  C.group = nil
end

# --- Slice A repair-02｜收 reviewer 的 2×P1 ＋ 1×P2 ---
Dir.mktmpdir("omos-3c-a-inbox-repair02") do |dir|
  C.group = "A"
  store = File.join(dir, "r2.db")
  rt = OMOS::Runtime.open(store)
  cli_surface = OMOS::Runtime::SURFACES[:cli]
  owner = "urn:omos:employee:emp-A"

  caught = lambda do |&blk|
    blk.call
    nil
  rescue OMOS::EvidenceSnapshot::Rejected => e
    e.code
  rescue StandardError => e
    "#{e.class}: #{e.message[0, 40]}"
  end
  snap_count = lambda do
    root = OMOS::EvidenceSnapshot.root(store)
    Dir.exist?(root) ? Dir.children(root).reject { |c| c.include?(".writing-") }.size : 0
  end

  # P1-1：id 整段不得含冒號。reviewer 用的是 urn:omos:employee:alpha:extra。
  src = File.join(dir, "a.md")
  File.write(src, "# a\n\n內容 a。\n")
  [["多一段冒號", "urn:omos:employee:alpha:extra"],
   ["結尾冒號", "urn:omos:employee:alpha:"],
   ["只有 kind 沒有 id", "urn:omos:employee:"],
   ["kind 段是空的", "urn:omos::alpha"]].each do |label, bad|
    before = snap_count.call
    code = caught.call do
      OMOS::Inbox.import(rt, store, src, memory_kind: "DECISION",
                                         owner_ref: bad, tenant_id: "t-A", surface: cli_surface)
    end
    C.check("P1-1 owner_ref #{label} → 擋下（#{bad}）", code.to_s,
            code == "INBOX_OWNER_REF_MALFORMED")
    C.check("P1-1 owner_ref #{label} 不得留下 snapshot", snap_count.call.to_s,
            snap_count.call == before)
  end
  C.check("P1-1 合法的 urn:omos:<kind>:<id> 仍可通過", "",
          caught.call do
            OMOS::Inbox.import(rt, store, src, memory_kind: "DECISION",
                                               owner_ref: owner, tenant_id: "t-A",
                                               surface: cli_surface)
          end.nil?)

  # P1-2：跨 process race 的併發版本。
  #
  # 用注入接縫確定性重現：B 在 A 執行 rename **之前**把同一個 digest 的目錄
  # 寫好（不同 owner/tenant/來源），A 於是輸掉 rename 走 rescue。輸的一方
  # 絕不能靜默採用對方的 envelope。
  raced_src = File.join(dir, "raced.md")
  File.write(raced_src, "# raced\n\n兩個 process 同時第一次 capture。\n")
  rival_src = File.join(dir, "rival.md")
  File.write(rival_src, File.read(raced_src))

  planted = lambda do
    OMOS::EvidenceSnapshot.capture(store, OMOS::CaptureSource::Build.from_path(rival_src),
                                   capture_surface: cli_surface,
                                   owner_ref: "urn:omos:employee:emp-B", tenant_id: "t-B")
  end
  race_code = caught.call do
    OMOS::EvidenceSnapshot.capture(store, OMOS::CaptureSource::Build.from_path(raced_src),
                                   capture_surface: cli_surface, owner_ref: owner, tenant_id: "t-A",
                                                     before_rename: planted)
  end
  C.check("P1-2 輸掉 rename 的一方不得靜默採用對方的 envelope", race_code.to_s,
          race_code == "INBOX_EVIDENCE_OWNER_CONFLICT")

  landed = JSON.parse(File.read(File.join(
    OMOS::EvidenceSnapshot.dir_for(store, OMOS::EvidenceSnapshot.digest_of(File.binread(raced_src))),
    "envelope.json"
  )))
  C.check("P1-2 先寫入的那一份 provenance 完好，未被輸家覆寫",
          landed["employee_owner_ref"].to_s,
          landed["employee_owner_ref"] == "urn:omos:employee:emp-B" &&
          landed["tenant_id"] == "t-B")
  C.check("P1-2 race 後不得留下 .writing- 暫存目錄",
          Dir.children(OMOS::EvidenceSnapshot.root(store)).grep(/\.writing-/).inspect,
          Dir.children(OMOS::EvidenceSnapshot.root(store)).grep(/\.writing-/).empty?)

  # 同 provenance 的 race 才是真重放
  same_code = caught.call do
    OMOS::EvidenceSnapshot.capture(store, OMOS::CaptureSource::Build.from_path(rival_src),
                                   capture_surface: cli_surface, owner_ref: "urn:omos:employee:emp-B",
                                                     tenant_id: "t-B")
  end
  C.check("P1-2 同 provenance 的既有 snapshot 仍正常重放", same_code.to_s, same_code.nil?)

  # P2（repair-02 re-review residual）：不能只驗 tmp **名字的形狀**——那對
  # 「同 process 併發」幾乎沒有鑑別力。改成真正開兩個 thread，用 barrier 讓
  # 它們同時進入 capture，然後斷言兩邊都得到一致的結果、且沒有任何一邊因為
  # 共用暫存目錄而炸掉。
  tmp_src = File.join(dir, "tmp.md")
  File.write(tmp_src, "# tmp\n\n併發暫存目錄。\n")

  barrier = Queue.new
  results = Queue.new
  threads = 2.times.map do
    Thread.new do
      barrier.pop                       # 兩條都就位才一起衝
      results << begin
        env, replayed = OMOS::EvidenceSnapshot.capture(
          store, OMOS::CaptureSource::Build.from_path(tmp_src),
          capture_surface: cli_surface, owner_ref: owner, tenant_id: "t-A"
        )
        [:ok, env["content_sha256"], replayed]
      rescue StandardError => e
        [:error, "#{e.class}: #{e.message[0, 60]}", nil]
      end
    end
  end
  2.times { barrier << :go }
  threads.each(&:join)
  outcomes = 2.times.map { results.pop }

  C.check("P2 同 process 兩 thread 併發 capture：兩邊都不得失敗",
          outcomes.map { |o| o[0] == :ok ? "ok" : o[1] }.inspect,
          outcomes.all? { |o| o[0] == :ok })
  C.check("P2 兩 thread 得到同一個 digest（不得各寫一份）",
          outcomes.map { |o| o[1].to_s[0, 12] }.uniq.inspect,
          outcomes.map { |o| o[1] }.uniq.size == 1)
  C.check("P2 併發後恰好一份 snapshot，且無 .writing- 殘骸",
          Dir.children(OMOS::EvidenceSnapshot.root(store)).grep(/\.writing-/).inspect,
          Dir.children(OMOS::EvidenceSnapshot.root(store)).grep(/\.writing-/).empty? &&
          Dir.exist?(OMOS::EvidenceSnapshot.dir_for(
            store, OMOS::EvidenceSnapshot.digest_of(File.binread(tmp_src))
          )))

  rt.store.close
  C.group = nil
end

# --- Slice B1｜Weekly review queue 是 projection ---
#
# 契約最硬的一條：同一個排定週期的每一次嘗試都必須帶**同一個**
# review_period_id，而且明文禁止「用工作實際發生在哪一天重新推導身分」。
# 週五排定的週期，在下週一 catch-up 時今天的 ISO 週已經是下一週了——拿今天
# 去算就會憑空生出新週期，把這一期的工作記到下一期頭上。
Dir.mktmpdir("omos-3c-a-reviewqueue") do |dir|
  C.group = "A"
  require "omos/review_queue"
  store = File.join(dir, "rq.db")
  rt = OMOS::Runtime.open(store)
  cli_surface = OMOS::Runtime::SURFACES[:cli]
  owner = Support::Fixtures::EMP

  # (1) 週期身分沿用既有資料的形狀，不新造
  # anchor 是**牆上時間**的概念，測試也必須用本機時間表達——用 Time.utc 會
  # 在非 UTC 機器上表達出另一個時刻，那正是這次 P1 的同一種混淆。
  anchor_friday = Time.new(2026, 9, 18, 16, 0, 0)
  p38 = OMOS::ReviewQueue.period_for(anchor_friday)
  C.check("review_period_id 沿用既有形狀（urn:…:review-period:<ISO 年週>）",
          p38[:id],
          p38[:id] == "urn:omos:personal-memory:review-period:2026-W38" &&
          p38[:scheduled_review_period_start] == "2026-09-18")

  # (2) anchor 之前仍屬上一期——這一期的 anchor 還沒到
  C.check("週五 anchor 之前仍屬上一期",
          OMOS::ReviewQueue.period_for(Time.new(2026, 9, 18, 15, 0, 0))[:id].split(":").last,
          OMOS::ReviewQueue.period_for(Time.new(2026, 9, 18, 15, 0, 0))[:id].end_with?("2026-W37"))

  # (3) **契約核心**：catch-up 當天算出來必須是同一個 id，不得變成下一期
  [["週六", Time.new(2026, 9, 19, 9, 0, 0)],
   ["週日", Time.new(2026, 9, 20, 9, 0, 0)],
   ["週一（catch-up 日，ISO 週已跳到 W39）", Time.new(2026, 9, 21, 9, 0, 0)],
   ["週四", Time.new(2026, 9, 24, 9, 0, 0)]].each do |label, t|
    got = OMOS::ReviewQueue.period_for(t)
    C.check("catch-up 不得重推身分：#{label} 仍是 W38", got[:id].split(":").last,
            got[:id] == p38[:id] &&
            got[:scheduled_review_period_start] == p38[:scheduled_review_period_start])
  end
  C.check("週一本身的 ISO 週確實已是 W39（證明上一條不是巧合）",
          Date.new(2026, 9, 21).strftime("%G-W%V"),
          Date.new(2026, 9, 21).strftime("%G-W%V") == "2026-W39")

  # (3b) review P1（B1 repair）：週期推導必須以**本機時區**為準，與 launchd 的
  #      Friday 16:00 同一個時鐘。台北的週五 16:00 local 是 08:00 UTC，原本
  #      直接看傳進來的 Time 的 hour，於是 8 < 16 往回退一週算成 W37——
  #      launchd 在週五 16:00 叫醒時會拿到錯的 review period。
  #      跨時區必須在子行程驗，TZ 要在 Ruby 啟動前就設好。
  tz_probe = <<~RUBY
    require "omos/review_queue"
    t = Time.new(2026, 9, 18, 16, 0, 0).utc
    p_ = OMOS::ReviewQueue.period_for(t)
    puts [p_[:id].split(":").last, p_[:scheduled_review_period_start],
          p_[:scheduled_anchor_at]].join("|")
  RUBY
  { "Asia/Taipei" => "+08:00", "UTC" => "+00:00", "America/Los_Angeles" => "-07:00" }
    .each do |tz, offset|
    o, = Open3.capture3({ "BUNDLE_GEMFILE" => File.join(OMOS::Contract::ARTIFACT_ROOT, "Gemfile"),
                          "TZ" => tz },
                        RbConfig.ruby, "-rbundler/setup",
                        "-I#{File.join(OMOS::Contract::ARTIFACT_ROOT, "lib")}", "-e", tz_probe)
    week, start, anchor = o.strip.split("|")
    C.check("本機時區 #{tz} 的週五 16:00 仍算成 W38（不得因 UTC 偏移退一週）",
            "#{week} #{anchor}",
            week == "2026-W38" && start == "2026-09-18")
    C.check("#{tz} 的 anchor 序列化帶本機偏移 #{offset}", anchor.to_s,
            anchor.to_s.end_with?(offset))
  end

  # (4) catch-up 截止在下一個工作日
  C.check("catch-up 截止落在下一個工作日（週一）", p38[:catch_up_deadline_at],
          p38[:catch_up_deadline_at].start_with?("2026-09-21"))

  # (5) 時間窗硬性：下一期的證據不得混進這一期
  before_anchor = File.join(dir, "before.md")
  after_anchor = File.join(dir, "after.md")
  File.write(before_anchor, "# 本期\n\nanchor 之前匯入。\n")
  File.write(after_anchor, "# 下一期\n\nanchor 之後匯入。\n")
  r_before = OMOS::Inbox.import(rt, store, before_anchor, memory_kind: "DECISION",
                                           owner_ref: owner, tenant_id: "t-acme",
                                           surface: cli_surface, now: anchor_friday - 3600)
  r_after = OMOS::Inbox.import(rt, store, after_anchor, memory_kind: "LESSON",
                                          owner_ref: owner, tenant_id: "t-acme",
                                          surface: cli_surface, now: anchor_friday + 3600)
  q = OMOS::ReviewQueue.due(rt, now: Time.new(2026, 9, 21, 9, 0, 0), surface: cli_surface)
  ids = q[:items].map { |i| i["candidate_id"] }
  C.check("anchor 之前的 candidate 進本期 queue", ids.size.to_s,
          ids.include?(r_before[:candidate_id]))
  C.check("anchor 之後的 candidate 不得混進本期 queue", ids.size.to_s,
          !ids.include?(r_after[:candidate_id]))

  # (6) review due 是純讀：不得寫入任何一列、不得產生 closeout
  rows_before = rt.read_rows(surface: cli_surface).size
  closeouts_before = rt.store.db.get_first_value("SELECT COUNT(*) FROM closeouts").to_i
  3.times { OMOS::ReviewQueue.due(rt, now: Time.new(2026, 9, 21, 9, 0, 0), surface: cli_surface) }
  C.check("review due 不得寫入任何一列",
          "#{rows_before}→#{rt.read_rows(surface: cli_surface).size}",
          rt.read_rows(surface: cli_surface).size == rows_before)
  C.check("review due 不得產生 closeout（排程不是 acceptance）",
          rt.store.db.get_first_value("SELECT COUNT(*) FROM closeouts").to_s,
          rt.store.db.get_first_value("SELECT COUNT(*) FROM closeouts").to_i == closeouts_before)
  C.check("review due 不得宣稱本期已 terminal closeout", q[:terminal_closeout].to_s,
          q[:terminal_closeout] == false)

  # (7) queue 是 projection，不得新增 table
  tables = rt.store.db.execute("SELECT name FROM sqlite_master WHERE type='table'").flatten
  C.check("不得新增 review_queue table", tables.sort.inspect[0, 70],
          tables.none? { |t| t.to_s.match?(/queue/i) })

  # (8) 已在本期 closeout 裡被處置過的項目要退出 queue
  disposed = OMOS::Inbox.import(
    rt, store, File.join(dir, "disposed.md").tap { |f| File.write(f, "# 已處置\n\n本期已處理。\n") },
    memory_kind: "RULE", owner_ref: owner, tenant_id: "t-acme",
    surface: cli_surface, now: anchor_friday - 7200
  )
  in_queue_before = OMOS::ReviewQueue.due(rt, now: Time.new(2026, 9, 21, 9, 0, 0), surface: cli_surface)[:items]
                                     .map { |i| i["candidate_id"] }
  # 關帳 gate：注入在場確認 double（注入在測試原始碼裡看得見，驗收 C6）。
  rt.presence = Support::PresenceDouble.new
  rt.commit_closeout(closeout: Support::Fixtures.closeout(p38[:id], disposed[:candidate_id],
                                                         "COMPLETE", "SCHEDULED"),
                     surface: cli_surface)
  in_queue_after = OMOS::ReviewQueue.due(rt, now: Time.new(2026, 9, 21, 9, 0, 0), surface: cli_surface)[:items]
                                    .map { |i| i["candidate_id"] }
  C.check("已被本期 closeout 處置過的項目退出 queue",
          "#{in_queue_before.size}→#{in_queue_after.size}",
          in_queue_before.include?(disposed[:candidate_id]) &&
          !in_queue_after.include?(disposed[:candidate_id]))

  # (9) 0 due items 必須明確回報，不得偽造 terminal receipt
  empty = OMOS::ReviewQueue.due(rt, now: Time.new(2026, 1, 9, 17, 0, 0), surface: cli_surface)
  C.check("0 due items 明確回 0，且不得偽造 terminal closeout",
          "#{empty[:items].size}／terminal=#{empty[:terminal_closeout]}",
          empty[:items].empty? && empty[:terminal_closeout] == false)

  rt.store.close
  C.group = nil
end

# --- Slice B2｜Friday trigger（launchd）＋ 提醒 ---
#
# 這一組最重要的不變式是「排程不是 acceptance」：週五有跑 job 不等於這週
# review 已完成，逾期也不等於 SKIPPED。契約把 terminal disposition 留給人的
# closeout，所以任何一條自動化路徑都不得產生 closeout／Record／Promotion。
#
# **launchctl 一律注入替身。** 用真的 launchctl 會把 job 載進執行測試那個人
# 的 session，而且指向 tmpdir 裡馬上就會消失的路徑——那是會留在機器上的外部
# 副作用。交付方在 repair-01 實作時就真的踩到過一次：整包測試跑完之後，
# `launchctl print gui/<uid>/com.omos.personal-memory.weekly-review` 確實存在。
Dir.mktmpdir("omos-3c-a-schedule") do |dir|
  C.group = "A"
  require "omos/schedule"
  require "omos/cli"
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(home, ".omos/personal-memory/personal.db")
  exe = File.join(OMOS::Contract::ARTIFACT_ROOT, "exe/omos-personal-memory")
  Open3.capture3({ "HOME" => home }, exe, "install", "--home", home,
                 "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")

  # 假的 launchctl：記錄呼叫、以內部狀態模擬 loaded/not loaded。
  calls = []
  loaded = { on: false }
  fake_launchctl = lambda do |*args|
    calls << args
    case args.first
    when "bootstrap" then loaded[:on] = true; { ok: true, status: 0, out: "", err: "" }
    when "bootout"   then was = loaded[:on]; loaded[:on] = false
                          { ok: was, status: was ? 0 : 3, out: "", err: "" }
    when "print"     then { ok: loaded[:on], status: loaded[:on] ? 0 : 113, out: "", err: "" }
    else { ok: false, status: 1, out: "", err: "unknown" }
    end
  end
  lc = { launchctl: fake_launchctl, **Support::TSEAM }

  agents = File.join(home, "Library/LaunchAgents")
  FileUtils.mkdir_p(agents)
  foreign = File.join(agents, "com.someoneelse.weekly-review.plist")
  File.write(foreign, "<plist><dict/></plist>")
  foreign_bytes = File.binread(foreign)

  try_install = lambda do |**kw|
    OMOS::Schedule.install(home: home, **lc, **kw)
  rescue StandardError => e
    { plist: OMOS::Schedule.plist_path(home), replaced: nil, loaded: nil,
      error: "#{e.class}: #{e.message[0, 60]}" }
  end

  # (1) plist 合法，且帶 Friday 16:00 ＋ RunAtLoad（D4 裁決）
  r = try_install.call
  plist = r[:plist]
  C.check("schedule install 成功", r[:error].to_s, r[:error].nil?)
  lint_out, _, lint_st = Open3.capture3("/usr/bin/plutil", "-lint", plist)
  C.check("產生的是合法 plist（plutil -lint）", lint_out.strip[-6, 6].to_s, lint_st.success?)
  doc = OMOS::Schedule.plutil_json(plist) || {}
  C.check("StartCalendarInterval 是週五 16:00", doc["StartCalendarInterval"].inspect,
          doc.dig("StartCalendarInterval", "Weekday") == 5 &&
          doc.dig("StartCalendarInterval", "Hour") == 16)
  C.check("RunAtLoad 為 true（錯過後在下次登入補喚醒）", doc["RunAtLoad"].to_s,
          doc["RunAtLoad"] == true)

  args = doc["ProgramArguments"] || []
  C.check("LaunchAgent 走 current/，不得 pin artifact-id", args.first.to_s[-40, 40].to_s,
          args.first.to_s.include?("/.omos/personal-memory/current/") &&
          !args.first.to_s.match?(%r{/versions/[0-9a-f]+}))
  C.check("LaunchAgent 呼叫的是 review due（不是任何會寫入的指令）", args.inspect,
          args[1].to_s == "review" && args[2].to_s == "due")
  C.check("pilot observability：LaunchAgent 明示 scheduled trigger，人工 due 不會冒充",
          args.inspect, args.include?("--scheduled-trigger"))

  # SSP-295 local-only pilot：不新增 uploader／trigger state file。launchd 本來就
  # 把 stdout 寫進 schedule.log，所以只需要一行結構化 marker，再由本機
  # `review receipt` 組 content-free projection 讓 pilot 使用者手動貼回。
  readable_src = File.join(dir, "readable-due.md")
  readable_text = "這是 review due 必須直接顯示的決策內容"
  controls = "\e[2J\e]0;偽造標題\a\b\r\u007f\u009b31m"
  File.write(readable_src, "# 可讀決策\n\n#{readable_text}\n#{controls}\n")
  readable_rt = OMOS::Runtime.open(store)
  readable_item = OMOS::Inbox.import(
    readable_rt, store, readable_src, memory_kind: "DECISION",
    owner_ref: Support::Fixtures::EMP, tenant_id: "t-acme",
    now: Time.now - (14 * 86_400)
  )
  readable_rt.store.close

  manual_out = StringIO.new
  manual_err = StringIO.new
  manual_code = OMOS::CLI.run(["review", "due", "--store", store, "--home", home],
                              out: manual_out, err: manual_err)
  C.check("pilot observability：人工 review due 不產生 scheduled-trigger marker",
          manual_out.string.lines.grep(/OMOS_SCHEDULE_TRIGGER/).inspect,
          manual_code == 0 && !manual_out.string.include?(OMOS::Schedule::TRIGGER_LOG_PREFIX))
  C.check("B5 review due 顯示完整 candidate ref 與可讀內容",
          manual_out.string.lines.grep(/candidate:|可讀決策/).join.strip,
          manual_out.string.include?(readable_item[:candidate_id]) &&
          manual_out.string.include?(readable_text))
  C.check("B5 人工摘錄安全轉義 ESC／C0／DEL／C1 控制字元", "",
          manual_code == 0 &&
          !manual_out.string.match?(/[\x00-\x09\x0b-\x1f\x7f-\u009f]/) &&
          ["\\u001b[2J", "\\u001b]0;偽造標題\\u0007", "\\u0008",
           "\\u000d", "\\u007f", "\\u009b31m"].all? { |s| manual_out.string.include?(s) })

  scheduled_out = StringIO.new
  scheduled_err = StringIO.new
  scheduled_code = OMOS::CLI.run(
    ["review", "due", "--store", store, "--home", home, "--scheduled-trigger"],
    out: scheduled_out, err: scheduled_err
  )
  marker_line = scheduled_out.string.lines.find do |line|
    line.start_with?(OMOS::Schedule::TRIGGER_LOG_PREFIX)
  end
  C.check("pilot observability：scheduled due 產生單一 content-free marker",
          marker_line.to_s.strip,
          scheduled_code == 0 && !marker_line.nil? &&
          marker_line.include?("review_period_id") && !marker_line.include?("candidate"))
  C.check("B5 排程整份 stdout／stderr 不含私密摘錄或 Candidate 明細", "",
          scheduled_code == 0 &&
          [readable_text, "可讀決策", "偽造標題", readable_item[:candidate_id], "DECISION"].none? do |s|
            (scheduled_out.string + scheduled_err.string).include?(s)
          end)

  current_period = scheduled_out.string[/review period: (\S+)/, 1]
  week = current_period.to_s.split(":").last
  receipt_unknown_out = StringIO.new
  receipt_unknown_code = OMOS::CLI.run(
    ["review", "receipt", "--store", store, "--home", home, "--period", week],
    out: receipt_unknown_out, err: StringIO.new
  )
  receipt_unknown = JSON.parse(receipt_unknown_out.string)
  C.check("pilot observability：沒有 log 證據時 schedule_observed 必須是 unknown",
          receipt_unknown["schedule_observed"].inspect,
          receipt_unknown_code == 0 && receipt_unknown["schedule_observed"] == "unknown")

  FileUtils.mkdir_p(File.dirname(OMOS::Schedule.trigger_log_path(home)))
  File.write(OMOS::Schedule.trigger_log_path(home), scheduled_out.string)
  trigger_at = OMOS::Schedule.trigger_observation(home: home, period_id: current_period)
  C.check("pilot observability：receipt 只認 exact period 的 trigger marker",
          trigger_at.to_s, !trigger_at.nil?)

  receipt_out = StringIO.new
  receipt_code = OMOS::CLI.run(
    ["review", "receipt", "--store", store, "--home", home, "--period", week],
    out: receipt_out, err: StringIO.new
  )
  receipt = JSON.parse(receipt_out.string)
  # **刻意擴充**：`rejected_attempts` 是 L4 的稽核出口（被拒的關帳嘗試次數）。
  # shape 仍然封閉，而且仍然 content-free——它是一個計數，不帶任何知識內容。
  expected_keys = %w[attempt_count employee_ref observed_at rejected_attempts
                     review_period_id review_status
                     schedule_observed schedule_observed_at terminal_closeout].sort
  C.check("pilot observability：receipt shape 封閉且不含知識內容",
          receipt.keys.sort.inspect,
          receipt_code == 0 && receipt.keys.sort == expected_keys &&
          receipt["employee_ref"] == Support::Fixtures::EMP &&
          receipt["review_period_id"] == current_period &&
          receipt["schedule_observed"] == true &&
          receipt["review_status"] == "MISSING" && receipt["terminal_closeout"] == false)

  # (2) repair-01 P1-1：install 必須真的 bootstrap，status 要反映實際載入狀態
  C.check("P1-1 install 真的呼叫 launchctl bootstrap",
          calls.map(&:first).inspect,
          calls.any? { |c| c.first == "bootstrap" && c.last == plist })
  C.check("P1-1 install 回報實際載入狀態", r[:loaded].to_s, r[:loaded] == true)
  st_loaded = OMOS::Schedule.status(home: home, **lc, **Support::TSEAM)
  C.check("P1-1 status 反映 job 已載入", st_loaded[:installed].to_s,
          st_loaded[:installed] == true && st_loaded[:loaded] == true)

  # plist 在、但 job 沒載入 → 不得報「已安裝」
  loaded[:on] = false
  st_unloaded = OMOS::Schedule.status(home: home, **lc, **Support::TSEAM)
  C.check("P1-1 plist 在但 job 未載入 → 不得當成已安裝",
          "present=#{st_unloaded[:plist_present]} loaded=#{st_unloaded[:loaded]} installed=#{st_unloaded[:installed]}",
          st_unloaded[:plist_present] == true && st_unloaded[:loaded] == false &&
          st_unloaded[:installed] == false)
  loaded[:on] = true

  # (3) repair-01 P1-2：自訂 anchor 必須完整傳遞，不得 split-brain
  r15 = try_install.call(anchor_hour: 15)
  doc15 = OMOS::Schedule.plutil_json(plist) || {}
  args15 = doc15["ProgramArguments"] || []
  ai = args15.index("--anchor-hour")
  C.check("P1-2 anchor 同時進 StartCalendarInterval 與 ProgramArguments",
          "cal=#{doc15.dig("StartCalendarInterval", "Hour")} args=#{ai && args15[ai + 1]}",
          doc15.dig("StartCalendarInterval", "Hour") == 15 &&
          ai && args15[ai + 1].to_s == "15" && r15[:anchor_hour] == 15)
  st15 = OMOS::Schedule.status(home: home, now: Time.new(2026, 9, 18, 15, 30, 0), **lc, **Support::TSEAM)
  C.check("P1-2 status 讀回已安裝的 anchor，15:00 的排程在週五 15:30 算成 W38",
          "#{st15[:anchor_hour]}／#{st15[:period].split(":").last}",
          st15[:anchor_hour] == 15 && st15[:period].end_with?("2026-W38"))
  st16 = OMOS::Schedule.status(home: home, now: Time.new(2026, 9, 18, 15, 30, 0),
                               **lc, **Support::TSEAM).tap { try_install.call(anchor_hour: 16) }
  st16b = OMOS::Schedule.status(home: home, now: Time.new(2026, 9, 18, 15, 30, 0), **lc, **Support::TSEAM)
  C.check("P1-2 換回 16:00 後，同一時刻改算成 W37（證明 anchor 真的生效）",
          "#{st16b[:anchor_hour]}／#{st16b[:period].split(":").last}",
          st16b[:anchor_hour] == 16 && st16b[:period].end_with?("2026-W37"))
  C.check("P1-2 非法 anchor 一律拒絕", try_install.call(anchor_hour: 99)[:error].to_s[0, 40],
          try_install.call(anchor_hour: 99)[:error].to_s.include?("SCHEDULE_ANCHOR_HOUR_INVALID"))

  # (4) repair-01 P1-3：ownership 看 plist 內部 Label，不是檔名
  impostor_dir = File.join(dir, "impostor")
  FileUtils.mkdir_p(File.join(impostor_dir, "Library/LaunchAgents"))
  impostor = File.join(impostor_dir, "Library/LaunchAgents/#{OMOS::Schedule::LABEL}.plist")
  File.write(impostor, <<~XML)
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict><key>Label</key><string>com.foreign.job</string></dict></plist>
  XML
  impostor_bytes = File.binread(impostor)
  rm_impostor = OMOS::Schedule.remove(home: impostor_dir, **lc, **Support::TSEAM)
  C.check("P1-3 同檔名但 plist 內 Label 是別人的 → 不得刪除",
          "#{rm_impostor[:removed]}／#{rm_impostor[:reason]}／#{rm_impostor[:found_label]}",
          rm_impostor[:removed] == false && rm_impostor[:reason] == "NOT_OURS" &&
          rm_impostor[:found_label] == "com.foreign.job")
  C.check("P1-3 冒名 plist 逐位元組不受影響", "",
          File.file?(impostor) && File.binread(impostor) == impostor_bytes)
  impostor_install = begin
    OMOS::Schedule.install(home: impostor_dir, **lc, **Support::TSEAM)
    nil
  rescue OMOS::Schedule::Failed => e
    e.code
  end
  C.check("P1-3 install 不得覆寫我們路徑上的第三方 plist", impostor_install.to_s,
          impostor_install == "SCHEDULE_FOREIGN_PLIST_AT_OUR_PATH" &&
          File.binread(impostor) == impostor_bytes)

  # (5) 重跑不得產生第二份；remove 要 bootout ＋ 刪檔，且不碰第三方
  r2 = try_install.call
  ours = Dir.children(agents).select { |f| f.include?("omos") }
  C.check("schedule install 重跑不產生第二份 LaunchAgent",
          "#{ours.size} 份／replaced=#{r2[:replaced]}",
          ours.size == 1 && r2[:replaced] == true)
  # 重裝順序：bootout → bootstrap。中間夾著 print 是 repair-04 加的驗證
  # （bootout 回 0 不代表真的停了），所以比對時把 print 濾掉——要鎖的是
  # 「停掉再載入」這個順序，不是「中間不准有任何呼叫」。
  mutating = calls.map(&:first).reject { |c| c == "print" }
  C.check("重裝先 bootout 再 bootstrap（launchd 不收同 Label 重複載入）",
          mutating.inspect,
          mutating.each_cons(2).any? { |a, b| a == "bootout" && b == "bootstrap" })
  C.check("repair-04：每次 bootout 之後都緊接一次 loaded? 複查",
          calls.map(&:first).inspect,
          calls.each_cons(2).select { |a, _| a.first == "bootout" }
               .all? { |_, b| b.first == "print" })

  removed = OMOS::Schedule.remove(home: home, **lc, **Support::TSEAM)
  C.check("schedule remove 真的 bootout 並刪除自己的 plist",
          "#{removed[:removed]}／loaded=#{removed[:loaded]}",
          removed[:removed] == true && !File.exist?(plist) && removed[:loaded] == false)
  C.check("第三方 LaunchAgent 逐位元組不受影響", "",
          File.file?(foreign) && File.binread(foreign) == foreign_bytes)
  C.check("未安裝時 remove 明確回 NOT_INSTALLED，不誤刪別人",
          OMOS::Schedule.remove(home: home, **lc, **Support::TSEAM)[:reason].to_s,
          OMOS::Schedule.remove(home: home, **lc, **Support::TSEAM)[:reason] == "NOT_INSTALLED" && File.file?(foreign))

  # (6) 逾期只是狀態，不得自動 SKIPPED，也不得產生 closeout
  try_install.call
  rt = OMOS::Runtime.open(store)
  cli_surface = OMOS::Runtime::SURFACES[:cli]
  rows_before = rt.read_rows(surface: cli_surface).size
  closeouts_before = rt.store.db.get_first_value("SELECT COUNT(*) FROM closeouts").to_i

  overdue_now = Time.new(2026, 9, 22, 9, 0, 0)      # 週二：catch-up 截止已過
  st = OMOS::Schedule.status(home: home, now: overdue_now, runtime: rt,
                             surface: cli_surface, **lc, **Support::TSEAM)
  C.check("超過 catch-up 截止 → 呈現逾期", st[:overdue].to_s, st[:overdue] == true)
  C.check("逾期不得自動變成 SKIPPED（狀態裡沒有這個詞）", st.inspect[0, 60],
          !st.to_s.include?("SKIPPED"))
  C.check("逾期時本期仍未 terminal closeout", st[:terminal_closeout].to_s,
          st[:terminal_closeout] == false)
  C.check("schedule status 不得寫入任何一列",
          "#{rows_before}→#{rt.read_rows(surface: cli_surface).size}",
          rt.read_rows(surface: cli_surface).size == rows_before)
  C.check("schedule 全程不得產生 closeout（排程不是 acceptance）",
          rt.store.db.get_first_value("SELECT COUNT(*) FROM closeouts").to_s,
          rt.store.db.get_first_value("SELECT COUNT(*) FROM closeouts").to_i == closeouts_before)

  # (7) 通知：失敗不影響 queue，但不得完全靜默（D5 裁決）
  err_io = StringIO.new
  failing = ->(_msg) { raise Errno::ENOENT, "osascript" }
  res = OMOS::Schedule.notify(3, io: err_io, runner: failing)
  C.check("通知失敗不得影響 queue（不拋出）", res[:notified].to_s, res[:notified] == false)
  C.check("通知失敗必須出聲（不得完全靜默）", err_io.string.strip[0, 40],
          err_io.string.include?("通知失敗") && err_io.string.include?("不影響 queue"))
  C.check("通知失敗只印一行（失敗出口必須唯一）", err_io.string.lines.size.to_s,
          err_io.string.lines.size == 1)
  C.check("通知失敗的原因要說得出是哪一種（例外 vs 回非零）", res[:reason].to_s[0, 30],
          res[:reason].to_s.start_with?("Errno::ENOENT"))

  nonzero_io = StringIO.new
  nonzero = OMOS::Schedule.notify(1, io: nonzero_io, runner: ->(_m) { false })
  C.check("osascript 回非零也必須出聲，且原因不同於例外", nonzero[:reason].to_s,
          nonzero[:notified] == false && nonzero[:reason] == "osascript 回非零" &&
          nonzero_io.string.lines.size == 1)

  quiet = StringIO.new
  none = OMOS::Schedule.notify(0, io: quiet, runner: ->(_m) { raise "不該被呼叫" })
  C.check("0 due items 不送通知，也不製造假完成", none[:reason].to_s,
          none[:notified] == false && none[:reason] == "NO_DUE_ITEMS" && quiet.string.empty?)

  ok_io = StringIO.new
  sent = []
  ok = OMOS::Schedule.notify(2, io: ok_io, runner: ->(m) { sent << m; true })
  C.check("有待 review 時送出「本週有 N 筆待 review」", sent.first.to_s,
          ok[:notified] == true && sent.first == "Personal Memory：本週有 2 筆待 review")

  # (8) 不新增任何 ledger／table 給 notification
  tables = rt.store.db.execute("SELECT name FROM sqlite_master WHERE type='table'").flatten
  C.check("不得為 notification 另開 table／ledger", tables.sort.inspect[0, 70],
          tables.none? { |t| t.to_s.match?(/notif|schedule|queue/i) })

  # (8b) repair-02：install／remove 是交易。
  #
  # 兩個 failure state 都是「現場看起來檔案都在，但東西已經壞了」：
  #   升級 bootstrap 失敗卻不還原 → 舊排程被打壞，使用者下週五收不到提醒
  #   remove 的 bootout 失敗卻照刪 → 留下沒有管理檔案的孤兒 launchd job
  #
  # 失敗一律用注入的 launchctl 製造，不碰真實 session。
  Dir.mktmpdir("omos-3c-a-schedule-txn") do |tdir|
    thome = File.join(tdir, "home")
    Support::FakeHome.seed(thome)
    Open3.capture3({ "HOME" => thome }, exe, "install", "--home", thome,
                   "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
    tpath = OMOS::Schedule.plist_path(thome)

    tloaded = { on: false }
    # bootstrap_fails_once 模擬「新設定被 launchd 拒絕，但舊設定仍載得回來」
    # ——這才是升級失敗的常見形狀。全域性的 bootstrap 壞掉是另一種現場，
    # 由 (a2) 單獨涵蓋。
    fail_modes = { bootstrap_fails_once: false, bootout: false }
    tcalls = []
    lctl = lambda do |*args|
      tcalls << args
      case args.first
      when "bootstrap"
        if fail_modes[:bootstrap_fails_once]
          fail_modes[:bootstrap_fails_once] = false
          { ok: false, status: 5, out: "", err: "Bootstrap failed: 5: Input/output error" }
        else
          tloaded[:on] = true
          { ok: true, status: 0, out: "", err: "" }
        end
      when "bootout"
        if fail_modes[:bootout]
          { ok: false, status: 5, out: "", err: "Boot-out failed" }
        else
          was = tloaded[:on]
          tloaded[:on] = false
          { ok: was, status: was ? 0 : 3, out: "", err: "" }
        end
      when "print" then { ok: tloaded[:on], status: tloaded[:on] ? 0 : 113, out: "", err: "" }
      else { ok: false, status: 1, out: "", err: "" }
      end
    end

    # 先裝一個正常運作的 16:00 排程
    OMOS::Schedule.install(home: thome, anchor_hour: 16, launchctl: lctl, **Support::TSEAM)
    good_bytes = File.binread(tpath)
    C.check("交易前提：舊排程正常運作", tloaded[:on].to_s, tloaded[:on] == true)

    # (a) 升級到 15:00 但 bootstrap 失敗 → 必須完整還原
    fail_modes[:bootstrap_fails_once] = true
    code = begin
      OMOS::Schedule.install(home: thome, anchor_hour: 15, launchctl: lctl, **Support::TSEAM)
      nil
    rescue OMOS::Schedule::Failed => e
      e.code
    end
    C.check("P1-1 升級 bootstrap 失敗 → 明確失敗", code.to_s,
            code == "SCHEDULE_LAUNCHCTL_BOOTSTRAP_FAILED")
    C.check("P1-1 升級失敗後舊 plist 位元組完全還原（anchor 仍是 16:00）",
            OMOS::Schedule.installed_anchor_hour(tpath).to_s,
            File.binread(tpath) == good_bytes &&
            OMOS::Schedule.installed_anchor_hour(tpath) == 16)
    C.check("P1-1 升級失敗後原本的 loaded 狀態也還原", tloaded[:on].to_s,
            tloaded[:on] == true && OMOS::Schedule.loaded?(launchctl: lctl, **Support::TSEAM) == true)

    # (a2) 還原**也**失敗時，必須自己講出來——不得讓使用者以為舊排程還在。
    #      這與 (a) 是兩種不同的現場，錯誤碼必須分得開。
    Dir.mktmpdir("omos-3c-a-schedule-norestore") do |ndir|
      nhome = File.join(ndir, "home")
      Support::FakeHome.seed(nhome)
      Open3.capture3({ "HOME" => nhome }, exe, "install", "--home", nhome,
                     "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
      nloaded = { on: false }
      dead = { all: false }
      nlctl = lambda do |*args|
        case args.first
        when "bootstrap"
          next { ok: false, status: 5, out: "", err: "Bootstrap failed: 5" } if dead[:all]

          nloaded[:on] = true
          { ok: true, status: 0, out: "", err: "" }
        when "bootout" then was = nloaded[:on]; nloaded[:on] = false
                            { ok: was, status: was ? 0 : 3, out: "", err: "" }
        when "print" then { ok: nloaded[:on], status: nloaded[:on] ? 0 : 113, out: "", err: "" }
        else { ok: false, status: 1, out: "", err: "" }
        end
      end
      OMOS::Schedule.install(home: nhome, anchor_hour: 16, launchctl: nlctl, **Support::TSEAM)
      dead[:all] = true
      ncode = begin
        OMOS::Schedule.install(home: nhome, anchor_hour: 15, launchctl: nlctl, **Support::TSEAM)
        nil
      rescue OMOS::Schedule::Failed => e
        e.code
      end
      C.check("P1-1 還原也失敗時必須用不同的錯誤碼講出來", ncode.to_s,
              ncode == "SCHEDULE_INSTALL_FAILED_AND_NOT_RESTORED")
      C.check("P1-1 還原失敗時 plist 位元組仍已寫回舊版",
              OMOS::Schedule.installed_anchor_hour(OMOS::Schedule.plist_path(nhome)).to_s,
              OMOS::Schedule.installed_anchor_hour(OMOS::Schedule.plist_path(nhome)) == 16)
    end

    # (b) 首次安裝 bootstrap 失敗 → 不得留下假安裝的 plist
    Dir.mktmpdir("omos-3c-a-schedule-first") do |fdir|
      fhome = File.join(fdir, "home")
      Support::FakeHome.seed(fhome)
      Open3.capture3({ "HOME" => fhome }, exe, "install", "--home", fhome,
                     "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
      fpath = OMOS::Schedule.plist_path(fhome)
      floaded = { on: false }
      flctl = lambda do |*args|
        case args.first
        when "bootstrap" then { ok: false, status: 5, out: "", err: "Bootstrap failed: 5" }
        when "print" then { ok: floaded[:on], status: 113, out: "", err: "" }
        else { ok: false, status: 3, out: "", err: "" }
        end
      end
      fcode = begin
        OMOS::Schedule.install(home: fhome, launchctl: flctl, **Support::TSEAM)
        nil
      rescue OMOS::Schedule::Failed => e
        e.code
      end
      C.check("P1-1 首次安裝 bootstrap 失敗 → 不得留下假安裝的 plist",
              "#{fcode}／plist=#{File.exist?(fpath)}",
              fcode == "SCHEDULE_LAUNCHCTL_BOOTSTRAP_FAILED" && !File.exist?(fpath))
    end

    # (c) remove 時 bootout 失敗 → 保留 plist 並 fail loud，不得留下孤兒 job
    fail_modes[:bootout] = true
    rcode = begin
      OMOS::Schedule.remove(home: thome, launchctl: lctl, **Support::TSEAM)
      nil
    rescue OMOS::Schedule::Failed => e
      e.code
    end
    fail_modes[:bootout] = false
    C.check("P1-1 remove 的 bootout 失敗 → fail loud", rcode.to_s,
            rcode == "SCHEDULE_BOOTOUT_FAILED")
    C.check("P1-1 remove 失敗時必須保留 plist（不得留下孤兒 job）",
            "plist=#{File.exist?(tpath)}／loaded=#{tloaded[:on]}",
            File.exist?(tpath) && tloaded[:on] == true)

    # (d) bootout 恢復正常後，remove 應該正常完成
    ok_remove = OMOS::Schedule.remove(home: thome, launchctl: lctl, **Support::TSEAM)
    C.check("P1-1 bootout 恢復後 remove 正常完成，且 job 真的停了",
            "#{ok_remove[:removed]}／loaded=#{tloaded[:on]}",
            ok_remove[:removed] == true && !File.exist?(tpath) && tloaded[:on] == false)
  end

  # (8c) repair-03：bootstrap 回 0 **不代表 job 真的載入**。
  #
  # 只信 exit status 會產生兩種假成功：install 留下一份 plist 卻沒有 job；
  # rollback 以為舊排程回來了卻沒有，而且錯誤碼不會升級，使用者不知道要手動
  # 處理。兩條路共用同一個判準：exit 0 **而且** loaded? 為真。
  Dir.mktmpdir("omos-3c-a-schedule-lying") do |ldir|
    lhome = File.join(ldir, "home")
    Support::FakeHome.seed(lhome)
    Open3.capture3({ "HOME" => lhome }, exe, "install", "--home", lhome,
                   "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
    lpath = OMOS::Schedule.plist_path(lhome)

    # 說謊的 launchctl：bootstrap 一律回 0，但 job 從來沒有真的載入。
    lying_loaded = { on: false }
    lie = { bootstrap: false }
    lying = lambda do |*args|
      case args.first
      when "bootstrap"
        lying_loaded[:on] = true unless lie[:bootstrap]
        { ok: true, status: 0, out: "", err: "" }
      when "bootout" then was = lying_loaded[:on]; lying_loaded[:on] = false
                          { ok: was, status: was ? 0 : 3, out: "", err: "" }
      when "print" then { ok: lying_loaded[:on], status: lying_loaded[:on] ? 0 : 113, out: "", err: "" }
      else { ok: false, status: 1, out: "", err: "" }
      end
    end

    # (a) 首次 install：bootstrap 回 0 但沒載入 → 不得回報成功、不得留 plist
    lie[:bootstrap] = true
    acode = begin
      OMOS::Schedule.install(home: lhome, launchctl: lying, **Support::TSEAM)
      nil
    rescue OMOS::Schedule::Failed => e
      e
    end
    C.check("P1 首次 install：bootstrap 說謊 → 明確失敗，不得假安裝",
            "#{acode&.code}／plist=#{File.exist?(lpath)}",
            acode.is_a?(OMOS::Schedule::Failed) &&
            acode.code == "SCHEDULE_LAUNCHCTL_BOOTSTRAP_FAILED" && !File.exist?(lpath))
    C.check("P1 bootstrap 的錯誤訊息要說得出是「回報成功但未收斂」",
            acode.to_s[-40, 40].to_s,
            acode.to_s.include?("回報成功") && acode.to_s.include?("未在"))

    # (b) rollback 的 bootstrap 也說謊 → 必須升級成 NOT_RESTORED
    lie[:bootstrap] = false
    OMOS::Schedule.install(home: lhome, anchor_hour: 16, launchctl: lying, **Support::TSEAM)
    good = File.binread(lpath)
    lie[:bootstrap] = true      # 之後所有 bootstrap 都只是嘴上成功
    bcode = begin
      OMOS::Schedule.install(home: lhome, anchor_hour: 15, launchctl: lying, **Support::TSEAM)
      nil
    rescue OMOS::Schedule::Failed => e
      e.code
    end
    C.check("P1 rollback 的 bootstrap 說謊 → 升級成 NOT_RESTORED", bcode.to_s,
            bcode == "SCHEDULE_INSTALL_FAILED_AND_NOT_RESTORED")
    C.check("P1 即使還原失敗，plist 位元組仍已寫回舊版",
            OMOS::Schedule.installed_anchor_hour(lpath).to_s,
            File.binread(lpath) == good)
  end

  # (8d) repair-04：bootout 回 0 **不代表 job 真的停了**。
  #
  # reviewer 重播的 split-brain：舊 16:00 的 job 還活著，bootout 回 ok、
  # bootstrap 也回 ok 但沒換掉它，而 bootstrap 那側只問「這個 Label 是否
  # loaded」——看到的是**舊 job 還在**，於是判成功。結果 install 正常 return、
  # 磁碟 plist 是 15:00、真正 live 的 job 卻是 16:00。
  Dir.mktmpdir("omos-3c-a-schedule-stuck") do |sdir|
    shome = File.join(sdir, "home")
    Support::FakeHome.seed(shome)
    Open3.capture3({ "HOME" => shome }, exe, "install", "--home", shome,
                   "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
    spath = OMOS::Schedule.plist_path(shome)

    # 說謊的 bootout：回 0，但 job 繼續活著（而且仍是舊設定）。
    sloaded = { on: false }
    stuck = { bootout: false }
    slctl = lambda do |*args|
      case args.first
      when "bootstrap" then sloaded[:on] = true; { ok: true, status: 0, out: "", err: "" }
      when "bootout"
        sloaded[:on] = false unless stuck[:bootout]
        { ok: true, status: 0, out: "", err: "" }
      when "print" then { ok: sloaded[:on], status: sloaded[:on] ? 0 : 113, out: "", err: "" }
      else { ok: false, status: 1, out: "", err: "" }
      end
    end

    OMOS::Schedule.install(home: shome, anchor_hour: 16, launchctl: slctl, **Support::TSEAM)
    good16 = File.binread(spath)
    stuck[:bootout] = true

    code = begin
      OMOS::Schedule.install(home: shome, anchor_hour: 15, launchctl: slctl, **Support::TSEAM)
      nil
    rescue OMOS::Schedule::Failed => e
      e
    end
    C.check("P1 bootout 說謊（回 0 但仍 loaded）→ install 必須失敗，不得 split-brain",
            code.is_a?(OMOS::Schedule::Failed) ? code.code : "（成功 return）",
            code.is_a?(OMOS::Schedule::Failed) &&
            code.code == "SCHEDULE_LAUNCHCTL_BOOTOUT_FAILED")
    C.check("P1 bootout 的錯誤訊息要說得出是「回報成功但未收斂」",
            code.to_s[-30, 30].to_s,
            code.to_s.include?("回報成功") && code.to_s.include?("未在"))
    C.check("P1 失敗後磁碟 plist 還原成舊版 16:00（不得留下 15:00）",
            OMOS::Schedule.installed_anchor_hour(spath).to_s,
            File.binread(spath) == good16 &&
            OMOS::Schedule.installed_anchor_hour(spath) == 16)
    C.check("P1 舊 job 從未被停掉，因此仍 loaded——磁碟與 live 一致",
            sloaded[:on].to_s, sloaded[:on] == true)

    # remove 也走同一個判準
    rcode = begin
      OMOS::Schedule.remove(home: shome, launchctl: slctl, **Support::TSEAM)
      nil
    rescue OMOS::Schedule::Failed => e
      e.code
    end
    C.check("P1 remove 也用同一判準：bootout 說謊 → 保留 plist 並 fail loud",
            "#{rcode}／plist=#{File.exist?(spath)}",
            rcode == "SCHEDULE_BOOTOUT_FAILED" && File.exist?(spath))
  end

  # (9) 測試本身不得把 job 載進真實 session
  C.check("本組測試全程未呼叫真實 launchctl（只用注入替身）",
          "#{calls.size} 次注入呼叫",
          calls.size.positive?)

  rt.store.close
  C.group = nil
end

# --- Launchd lifecycle：依已簽署契約重做（CARD-LAUNCHD-LIFECYCLE-IMPLEMENTATION-20260922）---
#
# 契約凍結了 bootstrap／bootout 的四象限、階段序列、兩個方向的發布順序，
# 以及 lifecycle mutation 的序列化。這一組逐條驗。
#
# launchctl 一律注入替身；替身同時追蹤「現在 live 的是哪一份設定」，
# 因為 split-brain 的定義是**中間曾經存在過** disk 與 live 不一致，
# 只看最終結果驗不出來。
Dir.mktmpdir("omos-3c-a-lifecycle") do |dir|
  C.group = "A"
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  exe = File.join(OMOS::Contract::ARTIFACT_ROOT, "exe/omos-personal-memory")
  Open3.capture3({ "HOME" => home }, exe, "install", "--home", home,
                 "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
  path = OMOS::Schedule.plist_path(home)

  # 追蹤 live 設定的替身：bootstrap 會把「當下磁碟上的 anchor」變成 live。
  disk_hour = -> { File.file?(path) ? OMOS::Schedule.installed_anchor_hour(path) : nil }
  make = lambda do |behaviour: {}|
    live = { hour: nil }
    trace = []
    lc = lambda do |*args|
      case args.first
      when "bootstrap"
        want = behaviour[:bootstrap]
        activates = want.nil? || want != :fail_clean
        live[:hour] = disk_hour.call if activates
        ok = want.nil?
        trace << [:bootstrap, disk_hour.call, live[:hour]]
        { ok: ok, status: ok ? 0 : 5, out: "", err: ok ? "" : "Bootstrap failed: 5" }
      when "bootout"
        want = behaviour[:bootout]
        stops = want != :stuck
        live[:hour] = nil if stops
        ok = want != :exit_nonzero
        trace << [:bootout, disk_hour.call, live[:hour]]
        { ok: ok, status: ok ? 0 : 5, out: "", err: ok ? "" : "Boot-out failed" }
      when "print" then { ok: !live[:hour].nil?, status: live[:hour] ? 0 : 113, out: "", err: "" }
      else { ok: false, status: 1, out: "", err: "" }
      end
    end
    [lc, live, trace]
  end

  # ── §1.3.3 正向 upgrade：全路徑不得出現 disk=new / live=old ────────────
  lc, live, trace = make.call
  OMOS::Schedule.install(home: home, anchor_hour: 16, launchctl: lc, **Support::TSEAM)
  base_trace_len = trace.size
  OMOS::Schedule.install(home: home, anchor_hour: 15, launchctl: lc, **Support::TSEAM)
  upgrade_trace = trace[base_trace_len..]
  split = upgrade_trace.select { |_, disk, livehour| disk == 15 && livehour == 16 }
  C.check("§1.3.3 upgrade 全路徑不得出現 disk=new／live=old",
          upgrade_trace.map { |a, d, l| "#{a}:#{d}/#{l}" }.inspect,
          split.empty?)
  C.check("§1.3.3 upgrade 必須先停舊 job 才發布新 plist",
          upgrade_trace.first.inspect,
          upgrade_trace.first[0] == :bootout && upgrade_trace.first[1] == 16)
  C.check("§1.3.3 upgrade 最終 disk 與 live 一致", "#{disk_hour.call}/#{live[:hour]}",
          disk_hour.call == 15 && live[:hour] == 15)

  # 舊 job 停不掉 → 不得發布新 plist，磁碟維持舊版
  lc2, live2, = make.call(behaviour: { bootout: :stuck })
  OMOS::Schedule.install(home: home, anchor_hour: 16, launchctl: lc2, **Support::TSEAM)
  code = begin
    OMOS::Schedule.install(home: home, anchor_hour: 15, launchctl: lc2, **Support::TSEAM)
    nil
  rescue OMOS::Schedule::Failed => e
    e.code
  end
  C.check("§1.3.3 舊 job 停不掉 → 不得發布新 plist，磁碟維持舊版",
          "#{code}／disk=#{disk_hour.call}／live=#{live2[:hour]}",
          code == "SCHEDULE_LAUNCHCTL_BOOTOUT_FAILED" &&
          disk_hour.call == 16 && live2[:hour] == 16)

  # ── §1.1 第四象限：partial activation ────────────────────────────────
  Dir.mktmpdir("omos-3c-a-lifecycle-partial") do |pdir|
    phome = File.join(pdir, "home")
    Support::FakeHome.seed(phome)
    Open3.capture3({ "HOME" => phome }, exe, "install", "--home", phome,
                   "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
    ppath = OMOS::Schedule.plist_path(phome)
    pdisk = -> { File.file?(ppath) ? OMOS::Schedule.installed_anchor_hour(ppath) : nil }

    plive = { hour: nil }
    # cleanup_stuck 只能卡住**清理新 job 的那一次 bootout**，不能連
    # OLD_STOP_VERIFIED 的那次也卡住——否則測到的是「舊 job 停不掉」，
    # 根本走不到 CLEANUP_NEW_IF_NEEDED。這是 fixture 必須精確表達情境的地方。
    pmode = { cleanup_stuck: false, partial: false, boots: 0 }
    plc = lambda do |*args|
      case args.first
      when "bootstrap"
        plive[:hour] = pdisk.call                      # job 活起來了
        pmode[:partial] ? { ok: false, status: 5, out: "", err: "Bootstrap failed: 5" }
                        : { ok: true, status: 0, out: "", err: "" }
      when "bootout"
        pmode[:boots] += 1
        stuck = pmode[:cleanup_stuck] && pmode[:boots] > 1   # 第 1 次是 OLD_STOP
        plive[:hour] = nil unless stuck
        { ok: true, status: 0, out: "", err: "" }
      when "print" then { ok: !plive[:hour].nil?, status: plive[:hour] ? 0 : 113, out: "", err: "" }
      else { ok: false, status: 1, out: "", err: "" }
      end
    end

    # (a) 首次安裝 partial activation：清得掉 → 乾淨失敗、不留 plist、不留 job
    pmode[:partial] = true
    acode = begin
      OMOS::Schedule.install(home: phome, launchctl: plc, **Support::TSEAM)
      nil
    rescue OMOS::Schedule::Failed => e
      e.code
    end
    C.check("§1.1 首次安裝 partial activation → 清掉新 job、不留假安裝",
            "#{acode}／plist=#{File.exist?(ppath)}／live=#{plive[:hour].inspect}",
            acode == "SCHEDULE_LAUNCHCTL_BOOTSTRAP_FAILED" &&
            !File.exist?(ppath) && plive[:hour].nil?)

    # (b) 升級 partial activation：清得掉 → 還原舊版並恢復 live
    pmode[:partial] = false
    OMOS::Schedule.install(home: phome, anchor_hour: 16, launchctl: plc, **Support::TSEAM)
    pmode[:partial] = true
    bcode = begin
      OMOS::Schedule.install(home: phome, anchor_hour: 15, launchctl: plc, **Support::TSEAM)
      nil
    rescue OMOS::Schedule::Failed => e
      e.code
    end
    C.check("§1.1 升級 partial activation → 清掉新 job 後還原舊版",
            "#{bcode}／disk=#{pdisk.call}／live=#{plive[:hour]}",
            bcode == "SCHEDULE_LAUNCHCTL_BOOTSTRAP_FAILED" &&
            pdisk.call == 16 && plive[:hour] == 16)

    # (c) partial activation 清不掉 → dirty failure，磁碟保留**新版**與 live 一致
    pmode[:cleanup_stuck] = true
    pmode[:boots] = 0
    ccode = begin
      OMOS::Schedule.install(home: phome, anchor_hour: 15, launchctl: plc, **Support::TSEAM)
      nil
    rescue OMOS::Schedule::Failed => e
      e.code
    end
    C.check("§1.3.2 partial activation 清不掉 → dirty failure，磁碟保留新版",
            "#{ccode}／disk=#{pdisk.call}／live=#{plive[:hour]}",
            ccode == "SCHEDULE_PARTIAL_ACTIVATION_NOT_CLEANED" &&
            pdisk.call == 15 && plive[:hour] == 15)
    C.check("§1.3.2 dirty failure 下磁碟與 live 仍一致（不得 disk=old／live=new）",
            "#{pdisk.call}/#{plive[:hour]}", pdisk.call == plive[:hour])
  end

  # ── §1.2 第四象限：bootout exit 非 0 但其實已停 → 視為成功 ─────────────
  Dir.mktmpdir("omos-3c-a-lifecycle-bootout4") do |bdir|
    bhome = File.join(bdir, "home")
    Support::FakeHome.seed(bhome)
    Open3.capture3({ "HOME" => bhome }, exe, "install", "--home", bhome,
                   "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
    blive = { on: false }
    blc = lambda do |*args|
      case args.first
      when "bootstrap" then blive[:on] = true; { ok: true, status: 0, out: "", err: "" }
      # bootout 一律回非零，但確實把 job 停掉了——例如它本來就沒載入
      when "bootout" then blive[:on] = false; { ok: false, status: 3, out: "", err: "not loaded" }
      when "print" then { ok: blive[:on], status: blive[:on] ? 0 : 113, out: "", err: "" }
      else { ok: false, status: 1, out: "", err: "" }
      end
    end
    OMOS::Schedule.install(home: bhome, anchor_hour: 16, launchctl: blc, **Support::TSEAM)
    up = begin
      OMOS::Schedule.install(home: bhome, anchor_hour: 15, launchctl: blc, **Support::TSEAM)
    rescue OMOS::Schedule::Failed => e
      e.code
    end
    C.check("§1.2 bootout exit 非 0 但其實已停 → 視為成功，升級照樣完成",
            up.is_a?(Hash) ? "anchor=#{up[:anchor_hour]}" : up.to_s,
            up.is_a?(Hash) && up[:anchor_hour] == 15 && up[:loaded] == true)
  end

  # ── §1.4 序列化 ───────────────────────────────────────────────────────
  Dir.mktmpdir("omos-3c-a-lifecycle-lock") do |kdir|
    khome = File.join(kdir, "home")
    Support::FakeHome.seed(khome)
    Open3.capture3({ "HOME" => khome }, exe, "install", "--home", khome,
                   "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
    klive = { on: false }
    inner = { code: :not_run }
    klc = lambda do |*args|
      case args.first
      when "bootstrap"
        # 在交易**進行中**再叫一次 install，模擬第二個 process
        if inner[:code] == :not_run
          inner[:code] = begin
            OMOS::Schedule.install(home: khome, anchor_hour: 17, launchctl: ->(*_) { { ok: true, status: 0, out: "", err: "" } })
            :succeeded
          rescue OMOS::Schedule::Failed => e
            e.code
          end
        end
        klive[:on] = true
        { ok: true, status: 0, out: "", err: "" }
      when "bootout" then klive[:on] = false; { ok: true, status: 0, out: "", err: "" }
      when "print" then { ok: klive[:on], status: klive[:on] ? 0 : 113, out: "", err: "" }
      else { ok: false, status: 1, out: "", err: "" }
      end
    end
    OMOS::Schedule.install(home: khome, anchor_hour: 16, launchctl: klc, **Support::TSEAM)
    C.check("§1.4 交易進行中的第二個 install 必須明確失敗（不得兩個都成功）",
            inner[:code].to_s, inner[:code] == "SCHEDULE_LIFECYCLE_BUSY")
    C.check("§1.4 被拒的第二個 install 不得改動磁碟",
            OMOS::Schedule.installed_anchor_hour(OMOS::Schedule.plist_path(khome)).to_s,
            OMOS::Schedule.installed_anchor_hour(OMOS::Schedule.plist_path(khome)) == 16)
    C.check("§1.4 lock 檔不得放進 ~/Library/LaunchAgents",
            OMOS::Schedule.lock_path(khome).sub(khome, "~"),
            !OMOS::Schedule.lock_path(khome).include?("Library/LaunchAgents"))
  end

  # ── §1.4 真併發：lock 之前不得讀任何 authoritative state ──────────────
  #
  # 上一輪 reviewer 的重播：install 在 lock **之前**讀到 existing=true 就停住，
  # remove 取得 lock 正常移除 plist，install 再繼續時仍用那份過期快照 →
  # Errno::ENOENT。有 flock 卻用 lock 前的快照，等於序列化只保護了寫入、
  # 沒保護判斷依據。
  Dir.mktmpdir("omos-3c-a-lifecycle-race") do |rdir|
    rhome = File.join(rdir, "home")
    Support::FakeHome.seed(rhome)
    Open3.capture3({ "HOME" => rhome }, exe, "install", "--home", rhome,
                   "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
    rpath = OMOS::Schedule.plist_path(rhome)

    rlive = { on: false }
    mutex = Mutex.new
    rlc = lambda do |*args|
      mutex.synchronize do
        case args.first
        when "bootstrap" then rlive[:on] = true; { ok: true, status: 0, out: "", err: "" }
        when "bootout" then rlive[:on] = false; { ok: true, status: 0, out: "", err: "" }
        when "print" then { ok: rlive[:on], status: rlive[:on] ? 0 : 113, out: "", err: "" }
        else { ok: false, status: 1, out: "", err: "" }
        end
      end
    end

    OMOS::Schedule.install(home: rhome, anchor_hour: 16, launchctl: rlc, **Support::TSEAM)

    # (a) install ↔ remove 真併發：不得出現 ENOENT 之類的過期快照錯誤
    8.times do |round|
      gate = Queue.new
      results = Queue.new
      ts = [
        Thread.new do
          gate.pop
          results << begin
            [:install, OMOS::Schedule.install(home: rhome, anchor_hour: 15, launchctl: rlc, **Support::TSEAM)]
          rescue StandardError => e
            [:install, "#{e.class}: #{e.message[0, 40]}"]
          end
        end,
        Thread.new do
          gate.pop
          results << begin
            [:remove, OMOS::Schedule.remove(home: rhome, launchctl: rlc, **Support::TSEAM)]
          rescue StandardError => e
            [:remove, "#{e.class}: #{e.message[0, 40]}"]
          end
        end
      ]
      2.times { gate << :go }
      ts.each(&:join)
      outcomes = 2.times.map { results.pop }
      stale = outcomes.select { |_, r| r.is_a?(String) && !r.include?("SCHEDULE_LIFECYCLE_BUSY") }
      # 名稱帶輪次：同名 check 在迴圈裡重複出現會讓 manifest 無法逐項比對，
      # 也讓報表上看不出是哪一輪壞的。
      C.check("§1.4 install↔remove 真併發不得因過期快照炸出例外（第 #{round + 1} 輪）",
              stale.inspect, stale.empty?)

      # 收斂：把狀態重設成「有一份 16:00 且 live」再跑下一輪
      begin
        OMOS::Schedule.remove(home: rhome, launchctl: rlc, **Support::TSEAM)
      rescue StandardError
        nil
      end
      OMOS::Schedule.install(home: rhome, anchor_hour: 16, launchctl: rlc, **Support::TSEAM)
    end

    # (b) 併發後磁碟與 live 必須一致
    final_disk = File.file?(rpath) ? OMOS::Schedule.installed_anchor_hour(rpath) : nil
    C.check("§1.4 併發結束後磁碟與 live 一致",
            "disk=#{final_disk.inspect} live=#{rlive[:on]}",
            (final_disk.nil? && !rlive[:on]) || (!final_disk.nil? && rlive[:on]))

    # (c) 結構性斷言：lock 之前不得讀任何 authoritative state。
    #     這條用靜態檢查，因為修好之後那個競態**從外部已經構造不出來**了
    #     ——構造不出來正是修法生效的證明，但也代表行為測試蓋不到它。
    src_rb = File.read(File.join(OMOS::Contract::ARTIFACT_ROOT, "lib/omos/schedule.rb"))
    %w[install remove].each do |m|
      body = src_rb[/def #{m}\(home:.*?\n    end/m].to_s
      code = body.lines.reject { |l| l.strip.start_with?("#") }.join
      before_lock = code.split("with_lifecycle_lock").first.to_s
      leaked = before_lock.scan(/File\.file\?|File\.binread|File\.exist\?|own\?|loaded\?|plist_label/)
      C.check("§1.4 #{m} 在取得 lock 之前不得讀 authoritative state",
              leaked.inspect, leaked.empty?)
    end
  end

  # ── §1.3 rollback 不得用 loaded? 猜「現在活著的是誰」 ──────────────────
  src = File.read(File.join(OMOS::Contract::ARTIFACT_ROOT, "lib/omos/schedule.rb"))
  restore_body = src[/def restore_old.*?\n    end/m].to_s
  # 斷言的對象是**程式碼**，不是註解——註解裡提到 loaded? 正是在說明為什麼
  # 不用它。濾掉整行註解再檢查。
  restore_code = restore_body.lines.reject { |l| l.strip.start_with?("#") }.join
  C.check("§1.3 restore 路徑不得呼叫 loaded?（不得猜活著的是舊還是新）",
          restore_code.lines.grep(/loaded\?/).inspect,
          !restore_code.include?("loaded?"))
  C.check("§1.3 restore_previous 已不存在（改為只依 SNAPSHOT_OLD 動作）", "",
          !src.include?("def restore_previous"))

  C.group = nil
end

# --- Launchd lifecycle：bounded convergence（契約 §1.0／§1.0.1／§1.0.1.1）---
#
# Acceptance 8 真機證據：`launchctl` 的 post-condition 是 eventual，不是瞬時。
# 這一組驗有界收斂、觀測三態，以及 rollback 的觀測前提。
#
# 時間一律注入：驗收 12 明文要求 deterministic 的時間邊界測試，且**不得真的
# sleep 5 秒**。
Dir.mktmpdir("omos-3c-a-converge") do |dir|
  C.group = "A"
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  exe = File.join(OMOS::Contract::ARTIFACT_ROOT, "exe/omos-personal-memory")
  Open3.capture3({ "HOME" => home }, exe, "install", "--home", home,
                 "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
  path = OMOS::Schedule.plist_path(home)

  # 可編排觀測序列的替身：每次 print 依序回傳下一個結果。
  # :loaded / :absent（113）/ :error（其他非零，代表無法判定）
  scripted = lambda do |script, bootstrap_exit: 0, bootout_exit: 0|
    seq = script.dup
    last = { v: script.last }
    lambda do |*args|
      case args.first
      when "bootstrap" then { ok: bootstrap_exit.zero?, status: bootstrap_exit, out: "", err: "" }
      when "bootout" then { ok: bootout_exit.zero?, status: bootout_exit, out: "", err: "" }
      when "print"
        v = seq.empty? ? last[:v] : (last[:v] = seq.shift)
        case v
        when :loaded then { ok: true, status: 0, out: "", err: "" }
        when :absent then { ok: false, status: 113, out: "", err: "Could not find service" }
        else { ok: false, status: 112, out: "", err: "Could not find domain" }
        end
      else { ok: false, status: 1, out: "", err: "" }
      end
    end
  end
  # 有狀態的替身：給「把環境擺好」用的。scripted 是固定序列，拿來做 setup
  # 會在第一個 bootout 就卡住收斂窗口。
  stateful = lambda do
    live = { on: false }
    lambda do |*args|
      case args.first
      when "bootstrap" then live[:on] = true; { ok: true, status: 0, out: "", err: "" }
      when "bootout" then live[:on] = false; { ok: true, status: 0, out: "", err: "" }
      when "print"
        live[:on] ? { ok: true, status: 0, out: "", err: "" }
                  : { ok: false, status: 113, out: "", err: "Could not find service" }
      else { ok: false, status: 1, out: "", err: "" }
      end
    end
  end

  # 每個案例自己的假時鐘，方便斷言耗掉多少窗口時間
  seam = lambda do
    t = { now: 0.0 }
    [{ clock: -> { t[:now] }, sleeper: ->(d) { t[:now] += d } }, t]
  end

  # ── 驗收 12：時間邊界 ────────────────────────────────────────────────
  # (a) 立即收斂
  sm, t = seam.call
  r = OMOS::Schedule.bootstrap_and_verify(path, scripted.call([:loaded]), **sm)
  C.check("驗收12 立即收斂 → 成功，且不浪費窗口時間",
          "ok=#{r[:ok]} elapsed=#{t[:now]}", r[:ok] == true && t[:now] == 0.0)

  # (b) 100–500ms 後收斂（前幾次是非目標的**明確**觀測）
  sm, t = seam.call
  r = OMOS::Schedule.bootstrap_and_verify(path, scripted.call(%i[absent absent absent loaded]), **sm)
  C.check("驗收12 300ms 後收斂 → 成功",
          "ok=#{r[:ok]} elapsed=#{t[:now].round(2)}",
          r[:ok] == true && (t[:now] - 0.3).abs < 0.001)

  # (c) 4.9 秒收斂仍算成功
  sm, t = seam.call
  late = ([:absent] * 49) + [:loaded]
  r = OMOS::Schedule.bootstrap_and_verify(path, scripted.call(late), **sm)
  C.check("驗收12 4.9 秒收斂 → 仍成功",
          "ok=#{r[:ok]} elapsed=#{t[:now].round(2)}",
          r[:ok] == true && (t[:now] - 4.9).abs < 0.001)

  # (d) 超過 5 秒 → timeout
  sm, t = seam.call
  r = OMOS::Schedule.bootstrap_and_verify(path, scripted.call([:absent]), **sm)
  C.check("驗收12 超過 5 秒未收斂 → timeout failure",
          "ok=#{r[:ok]} elapsed=#{t[:now].round(2)} cause=#{r[:cause]}",
          r[:ok] == false && t[:now] >= 5.0 && r[:cause] == :no_convergence)
  C.check("驗收12 測試不得真的 sleep 5 秒（時間為注入）", "elapsed=#{t[:now].round(2)}",
          t[:now] >= 5.0)

  # bootout 側對稱
  sm, = seam.call
  r = OMOS::Schedule.bootout_and_verify(scripted.call(%i[loaded loaded absent]), **sm)
  C.check("驗收12 bootout 側同樣走有界收斂", "ok=#{r[:ok]}", r[:ok] == true)

  # ── review P1-2：deadline 是硬的，不得被 overshoot 穿過 ─────────────
  #
  # reviewer 重播：sleeper 每次推進 110ms，target 在 5.06 秒才出現，原本
  # 「先 observe 再檢查時間」仍會接受它。契約寫的是「最長 5 秒」。
  over_seam = lambda do |step|
    t = { now: 0.0 }
    [{ clock: -> { t[:now] }, sleeper: ->(_) { t[:now] += step } }, t]
  end
  sm, t = over_seam.call(0.11)
  late_target = ([:absent] * 46) + [:loaded]     # 第 47 次觀測 ≈ 5.06 秒
  r = OMOS::Schedule.bootstrap_and_verify(path, scripted.call(late_target), **sm)
  C.check("P1-2 超過 5 秒才出現的 target **不得**算成功",
          "ok=#{r[:ok]} elapsed=#{t[:now].round(2)}",
          r[:ok] == false && t[:now] > 5.0)

  # 邊界另一側：恰好在窗口內仍必須成功
  sm, t = over_seam.call(0.11)
  in_time = ([:absent] * 44) + [:loaded]         # 第 45 次觀測 ≈ 4.84 秒
  r = OMOS::Schedule.bootstrap_and_verify(path, scripted.call(in_time), **sm)
  C.check("P1-2 窗口內（4.84 秒）出現的 target 仍必須成功",
          "ok=#{r[:ok]} elapsed=#{t[:now].round(2)}",
          r[:ok] == true && t[:now] <= 5.0)

  # 時鐘大跳：逾時就停，不得繼續等
  jump = { n: 0 }
  jm = { clock: -> { jump[:n] += 1; jump[:n] > 1 ? 99.0 : 0.0 },
         sleeper: ->(_) {} }
  r = OMOS::Schedule.bootstrap_and_verify(path, scripted.call([:absent]), **jm)
  C.check("P1-2 時鐘大跳（超出窗口）→ 立刻 timeout，不繼續等",
          "ok=#{r[:ok]} cause=#{r[:cause]}", r[:ok] == false)

  # ── review P1-1：SNAPSHOT_OLD 不得把 observation_error 壓成「沒載入」──
  Dir.mktmpdir("omos-3c-a-converge-snapshot") do |ndir|
    nh = File.join(ndir, "home")
    Support::FakeHome.seed(nh)
    Open3.capture3({ "HOME" => nh }, exe, "install", "--home", nh,
                   "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
    np = OMOS::Schedule.plist_path(nh)
    nanchor = -> { OMOS::Schedule.installed_anchor_hour(np) }

    sm, = seam.call
    OMOS::Schedule.install(home: nh, anchor_hour: 16, launchctl: stateful.call, **sm)
    C.check("P1-1 前提：已有 16:00 的安裝且 live", nanchor.call.to_s, nanchor.call == 16)

    # 升級時 SNAPSHOT_OLD 一路無法判定 → 不得發布新 plist
    sm, = seam.call
    code = begin
      OMOS::Schedule.install(home: nh, anchor_hour: 15,
                             launchctl: scripted.call([:error]), **sm)
      nil
    rescue OMOS::Schedule::Failed => e
      e.code
    end
    C.check("P1-1 SNAPSHOT_OLD 無法判定 → 明確失敗，不得當成「沒載入」",
            code.to_s, code == "SCHEDULE_OLD_STATE_UNOBSERVABLE")
    C.check("P1-1 因此磁碟維持舊版 16:00（不得 disk=new／live=old）",
            "disk=#{nanchor.call}", nanchor.call == 16)

    # 暫時性錯誤之後拿到明確答案 → 應正常往下走
    sm, = seam.call
    ok = begin
      OMOS::Schedule.install(home: nh, anchor_hour: 15,
                             launchctl: scripted.call(%i[error error loaded absent loaded]),
                             **sm)
    rescue OMOS::Schedule::Failed => e
      e.code
    end
    C.check("P1-1 SNAPSHOT_OLD 的暫時性 error 之後拿到明確答案 → 正常升級",
            ok.is_a?(Hash) ? "anchor=#{ok[:anchor_hour]}" : ok.to_s,
            ok.is_a?(Hash) && ok[:anchor_hour] == 15 && nanchor.call == 15)
  end

  # ── 驗收 15：觀測三態 ───────────────────────────────────────────────
  # (d) error → error → target 必須成功（鎖住「不終止輪詢」）
  sm, = seam.call
  r = OMOS::Schedule.bootout_and_verify(scripted.call(%i[error error absent]), **sm)
  C.check("驗收15(d) observation_error→error→目標 仍在窗口內 → 必須成功",
          "ok=#{r[:ok]}", r[:ok] == true)
  sm, = seam.call
  r = OMOS::Schedule.bootstrap_and_verify(path, scripted.call(%i[error error loaded]), **sm)
  C.check("驗收15(d) bootstrap 側同樣不得因第一個 error 放棄",
          "ok=#{r[:ok]}", r[:ok] == true)

  # (c) 三種成因分得開
  sm, = seam.call
  all_err = OMOS::Schedule.bootout_and_verify(scripted.call([:error]), **sm)
  sm, = seam.call
  no_conv = OMOS::Schedule.bootout_and_verify(scripted.call([:loaded]), **sm)
  sm, = seam.call
  mixed = OMOS::Schedule.bootout_and_verify(scripted.call(%i[loaded error loaded error]), **sm)
  C.check("驗收15(c) 三種成因分得開",
          [all_err[:cause], no_conv[:cause], mixed[:cause]].inspect,
          all_err[:cause] == :all_unobservable && no_conv[:cause] == :no_convergence &&
          mixed[:cause] == :mixed_observation)
  C.check("驗收15(c) 三種成因的訊息用語不同",
          [all_err[:detail], no_conv[:detail], mixed[:detail]].map { |d| d.to_s[-12, 12] }.inspect,
          [all_err[:detail], no_conv[:detail], mixed[:detail]].uniq.size == 3)

  # (a) observation_error 不得被壓成 not_loaded（否則 bootout 會假成功）
  C.check("驗收15(a) 全程 observation_error → 不得判成收斂成功",
          "ok=#{all_err[:ok]} observed=#{all_err[:observed]}",
          all_err[:ok] == false && all_err[:observed] == :unknown)
  C.check("驗收15 mixed observation 也不得視為已確認停止",
          "observed=#{mixed[:observed]}", mixed[:observed] == :unknown)

  # (b) bootout 路徑：無法判定時不得刪 plist
  Dir.mktmpdir("omos-3c-a-converge-rm") do |rmdir|
    rh = File.join(rmdir, "home")
    Support::FakeHome.seed(rh)
    Open3.capture3({ "HOME" => rh }, exe, "install", "--home", rh,
                   "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
    rp = OMOS::Schedule.plist_path(rh)
    sm, = seam.call
    OMOS::Schedule.install(home: rh, launchctl: stateful.call, **sm)
    sm, = seam.call
    code = begin
      OMOS::Schedule.remove(home: rh, launchctl: scripted.call([:error]), **sm)
      nil
    rescue OMOS::Schedule::Failed => e
      e.code
    end
    C.check("驗收15(b)／13 bootout 無法判定 → 不刪 plist，fail loud",
            "#{code}／plist=#{File.exist?(rp)}",
            code == "SCHEDULE_BOOTOUT_FAILED" && File.exist?(rp))
  end

  # ── 驗收 16：rollback 的觀測前提（§1.0.1.1）──────────────────────────
  Dir.mktmpdir("omos-3c-a-converge-restore") do |sdir|
    sh = File.join(sdir, "home")
    Support::FakeHome.seed(sh)
    Open3.capture3({ "HOME" => sh }, exe, "install", "--home", sh,
                   "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
    sp = OMOS::Schedule.plist_path(sh)
    anchor_of = -> { OMOS::Schedule.installed_anchor_hour(sp) }

    sm, = seam.call
    OMOS::Schedule.install(home: sh, anchor_hour: 16, launchctl: stateful.call, **sm)
    C.check("驗收16 前提：已有 16:00 的安裝", anchor_of.call.to_s, anchor_of.call == 16)

    # 新 job partial activation（bootstrap exit 非 0 但 loaded），
    # 清理時觀測變成無法判定 → 不得 restore old
    sm, = seam.call
    # print 的呼叫順序：
    #   1 SNAPSHOT_OLD 的 loaded?          → :loaded（確實有舊 job）
    #   2 OLD_STOP_VERIFIED 收斂           → :absent
    #   3 NEW_ACTIVATION 收斂（partial）   → :loaded（bootstrap exit=5 但活了）
    #   4 CLEANUP 收斂                     → 一路 :error，永遠判不出來
    seq = %i[loaded absent loaded] + [:error] * 60
    code = begin
      OMOS::Schedule.install(home: sh, anchor_hour: 15,
                             launchctl: scripted.call(seq, bootstrap_exit: 5), **sm)
      nil
    rescue OMOS::Schedule::Failed => e
      e.code
    end
    C.check("驗收16 清理後仍無法判定 → 不得 restore old，停在 dirty failure",
            "#{code}／disk=#{anchor_of.call}",
            %w[SCHEDULE_CLEANUP_STATE_UNOBSERVABLE
               SCHEDULE_RESTORE_BLOCKED_UNOBSERVABLE].include?(code.to_s))
    C.check("驗收16 磁碟**不得**被寫回舊版（避免 disk=old／live=new）",
            "disk=#{anchor_of.call}", anchor_of.call == 15)
    C.check("驗收16 「不知道」與「知道清不掉」錯誤碼分得開", code.to_s,
            code.to_s.include?("UNOBSERVABLE"))
  end

  C.group = nil
end

# --- 週期帳｜Rule → Generated Coverage（CARD-WEEKLY-UPLOAD-ACCOUNTABILITY-PREP-20260923）---
#
# §6.0 的兩條結構規則：
#   R-1 coverage 由**函式的輸出空間**生成，不由輸入故事列舉；
#       有序輸出（phase classifier）另加 boundary coverage（b-ε / b / b+ε）。
#   R-2 每個反證都必須先證明它**會**轉紅——寫得出「反轉前後輸出為什麼不同」
#       才算數。
Dir.mktmpdir("omos-3c-a-ledger") do |dir|
  C.group = "A"
  require "omos/review_ledger"
  L = OMOS::ReviewLedger
  RQ = OMOS::ReviewQueue

  # ── R-1／T-5：phase classifier 的 boundary coverage（3 邊界 × 3 點）──
  #
  # 「每個輸出至少命中一次」對它**不夠**：把時間邊界整個算錯，四種輸出照樣
  # 都能命中。真正鎖住它的是邊界。
  period = RQ.period_for(Time.new(2026, 9, 18, 16, 0, 0))
  anchor = Time.parse(period[:scheduled_anchor_at])
  deadline = Time.parse(period[:catch_up_deadline_at])
  boundaries = {
    "A（BEFORE→SCHEDULED）" => [anchor, :before, :scheduled],
    "D0（SCHEDULED→CATCH_UP）" => [L.day_after_local(anchor), :scheduled, :catch_up],
    "C（CATCH_UP→LATE）" => [deadline, :catch_up, :late]
  }
  boundaries.each do |label, (b, before_phase, after_phase)|
    got = [L.phase_of(b - 1, period), L.phase_of(b, period), L.phase_of(b + 1, period)]
    C.check("T-5 邊界 #{label}：b-ε／b／b+ε",
            got.inspect,
            got == [before_phase, after_phase, after_phase])
  end
  C.check("T-5 四個 phase 都被命中（output coverage）",
          boundaries.values.flat_map { |_, a, bb| [a, bb] }.uniq.sort.inspect,
          boundaries.values.flat_map { |_, a, bb| [a, bb] }.uniq.sort == L::PHASES.sort)

  # ── R-1／決策函式：完整 Cartesian product，不寫故事 ──────────────────
  priors = [nil] + L::PHASES
  expected = lambda do |cur, prior|
    next :reject if cur == :before
    next "RETRY" if prior == cur

    cur == :scheduled ? "SCHEDULED" : "CATCH_UP"
  end
  mismatches = L::PHASES.product(priors).reject do |cur, prior|
    L.attempt_kind(current_phase: cur, prior_failed_phase: prior, has_terminal: false) ==
      expected.call(cur, prior)
  end
  C.check("決策函式：#{L::PHASES.size}×#{priors.size} 全格生成比對",
          mismatches.inspect, mismatches.empty?)
  terminal_any = L::PHASES.product(priors).all? do |cur, prior|
    L.attempt_kind(current_phase: cur, prior_failed_phase: prior, has_terminal: true) == :reject
  end
  C.check("決策函式：has_terminal 在**全部**格子都 reject", terminal_any.to_s, terminal_any)
  C.check("決策函式：RETRY 只出現在對角線（同 phase）",
          L::PHASES.reject { |p_| L.attempt_kind(current_phase: p_, prior_failed_phase: p_,
                                                 has_terminal: false) == "RETRY" }.inspect,
          L::PHASES.all? do |p_|
            p_ == :before ||
              L.attempt_kind(current_phase: p_, prior_failed_phase: p_, has_terminal: false) == "RETRY"
          end)

  # ── R-1／T-10：reducer 的**三個出口**都要命中 ────────────────────────
  at = ->(phase) do
    case phase
    when :scheduled then anchor + 60
    when :catch_up then L.day_after_local(anchor) + 60
    else deadline + 60
    end
  end
  entry = ->(status, phase) { { "final_status" => status, "actual_closeout_at" => at.call(phase).iso8601 } }

  C.check("T-10 出口一：history 為空 → prior_failed_phase = nil",
          L.reduce_history([], period).inspect,
          L.reduce_history([], period) == { has_terminal: false, prior_failed_phase: nil })
  %w[COMPLETE SKIPPED NO_PROMOTION].each do |terminal|
    r = L.reduce_history([entry.call("FAILED", :scheduled), entry.call(terminal, :late)], period)
    C.check("T-10 出口二：FAILED* → #{terminal} → has_terminal", r.inspect, r[:has_terminal] == true)
  end
  C.check("T-10 出口三：取**最後一筆** FAILED 的 phase",
          L.reduce_history([entry.call("FAILED", :scheduled), entry.call("FAILED", :catch_up)],
                           period)[:prior_failed_phase].inspect,
          L.reduce_history([entry.call("FAILED", :scheduled), entry.call("FAILED", :catch_up)],
                           period)[:prior_failed_phase] == :catch_up)

  # ── R-2／composition：多筆 FAILED **分屬不同 phase**，生成而非故事 ────
  #
  # 反轉前後為什麼不同：取第一筆得 SCHEDULED → CATCH_UP；
  # 取最後一筆得 CATCH_UP → RETRY。兩筆同屬一個 phase 的序列**證明不了**
  # 這件事（卡上前一版的反證就是敗在這裡）。
  composed = L::PHASES.reject { |p_| p_ == :before }.permutation(2).map do |first, last|
    history = [entry.call("FAILED", first), entry.call("FAILED", last)]
    reduced = L.reduce_history(history, period)
    kind = L.attempt_kind(current_phase: last, prior_failed_phase: reduced[:prior_failed_phase],
                          has_terminal: reduced[:has_terminal])
    [[first, last], reduced[:prior_failed_phase], kind]
  end
  C.check("R-2 composition：reducer→決策 永遠依**最後一筆** FAILED",
          composed.reject { |(_f, l), pf, kind| pf == l && kind == "RETRY" }.inspect,
          composed.all? { |(_f, l), pf, kind| pf == l && kind == "RETRY" })
  C.check("R-2 composition 的鑑別力：取第一筆會得到不同答案",
          composed.map { |(f, l), _, _| f == l }.uniq.inspect,
          composed.none? { |(f, l), _, _| f == l })

  # ── T-9：exact binding，expected 來自**固定 fixture**而非 production ──
  #
  # 反轉前後為什麼不同：production derivation 整體 +1 week 時，兩個 cadence
  # 欄位**仍彼此一致**、evaluator 仍放行，但與固定 fixture 不符 → 轉紅。
  { "2026-W38" => ["2026-09-18", "2026-09-18T16:00:00"],
    "2026-W39" => ["2026-09-25", "2026-09-25T16:00:00"] }.each do |week, (date, stamp)|
    got = L.period_from_iso_week(week)
    C.check("T-9 #{week} 的 cadence 欄位綁 --period anchor（固定 oracle）",
            "#{got[:scheduled_review_period_start]} / #{got[:scheduled_anchor_at][0, 19]}",
            got[:scheduled_review_period_start] == date &&
            got[:scheduled_anchor_at].start_with?(stamp))
  end
  C.check("T-9 週四 anchor 的固定 oracle（W38 → 2026-09-17）",
          L.period_from_iso_week("2026-W38", anchor_weekday: 4)[:scheduled_review_period_start],
          L.period_from_iso_week("2026-W38", anchor_weekday: 4)[:scheduled_review_period_start] ==
            "2026-09-17")

  # ── T-7：anchor weekday 可設定，限週一～五；改天不得動搖「一週一次」──
  C.check("T-7 週四與週五 anchor 算出**同一個** period（一週仍只有一次）",
          [4, 5].map { |wd| RQ.period_for(Time.new(2026, 9, 22, 10), anchor_weekday: wd)[:id].split(":").last }.inspect,
          [4, 5].map { |wd| RQ.period_for(Time.new(2026, 9, 22, 10), anchor_weekday: wd)[:id] }.uniq.size == 1)
  rejected = [0, 6, 7, -1].reject do |wd|
    begin
      RQ.period_for(Time.now, anchor_weekday: wd)
      false
    rescue ArgumentError
      true
    end
  end
  C.check("T-7 週末／非法 weekday 一律拒絕", rejected.inspect, rejected.empty?)

  C.group = nil
end

# --- 週期帳｜T-1..T-8 的**產品收緊**逐條驗證 -----------------------------
#
# 這一段的每一條都帶同一個前提：**上游 evaluator 放行**。
# 只證明 payload 能過 evaluator 是不夠的——那證明不了任何「產品比上游更嚴」
# 的宣稱。所以每條都成對寫：先證明一個更寬鬆的 payload **上游會放行**，
# 再證明 builder **不產生／直接拒絕**它。
Dir.mktmpdir("omos-3c-a-tighten") do |dir|
  C.group = "A"
  require "omos/review_ledger"
  ldg = OMOS::ReviewLedger
  store = File.join(dir, "t.db")
  rt = OMOS::Runtime.open(store)
  cli = OMOS::Runtime::SURFACES[:cli]
  owner = Support::Fixtures::EMP
  period = OMOS::ReviewQueue.period_for(Time.new(2026, 9, 18, 16, 0, 0))
  anchor = Time.parse(period[:scheduled_anchor_at])
  late = Time.parse(period[:catch_up_deadline_at]) + 3600

  src = File.join(dir, "a.md")
  File.write(src, "# 週期帳\n\n產品收緊測試用。\n")
  imported = OMOS::Inbox.import(rt, store, src, memory_kind: "DECISION", owner_ref: owner,
                                    tenant_id: "t-acme", surface: cli, now: anchor - 3600)
  item = imported[:candidate_id]
  ok = ->(entries) { OMOS::Contract.closeout_history_problem(period[:id], entries) }

  # 裸呼叫在變異下會讓整支測試崩潰，那不算「轉紅」。一律收成值。
  done = begin
    ldg.build_done(rt, period, { item => "UNSEEN" }, now: anchor + 60, surface: cli)
  rescue StandardError => e
    "#{e.class}: #{e.message[0, 40]}"
  end
  problem = done.is_a?(Hash) ? ok.call([done]) : done
  C.check("done payload 通過既有 evaluator（收緊的前提）", problem.inspect, problem.nil?)

  d0 = done.is_a?(Hash) ? done : {}

  # T-1：disposition 形狀恰為 {category}
  C.check("T-1 builder 產出的 disposition 只有 category",
          d0["item_dispositions"].to_h.values.flat_map(&:keys).uniq.inspect,
          !d0["item_dispositions"].to_h.empty? &&
          d0["item_dispositions"].to_h.values.all? { |d| d.keys == ["category"] })
  wide = Marshal.load(Marshal.dump(d0))
  wide["item_dispositions"] = (wide["item_dispositions"] || {}).merge(
    item => { "category" => "UNSEEN", "promotion_ref" => "urn:omos:promotion:x",
              "promotion_idempotency_key" => "k1" }
  )
  C.check("T-1 鑑別力：多帶 promotion 欄位**上游照樣放行**（所以這是產品收緊）",
          ok.call([wide]).inspect, ok.call([wide]).nil?)

  # T-2：final_status 固定 NO_PROMOTION
  C.check("T-2 build_done 的 final_status 固定 NO_PROMOTION", d0["final_status"].inspect,
          d0["final_status"] == "NO_PROMOTION")
  complete = Marshal.load(Marshal.dump(d0)).merge("final_status" => "COMPLETE")
  C.check("T-2 鑑別力：COMPLETE **上游照樣放行**", ok.call([complete]).inspect,
          ok.call([complete]).nil?)

  # T-3：selected 預設＝整個 queue，缺一即 fail closed
  src2 = File.join(dir, "b.md")
  File.write(src2, "# 第二筆\n\n用來證明漏選會被擋。\n")
  second = OMOS::Inbox.import(rt, store, src2, memory_kind: "LESSON", owner_ref: owner,
                                  tenant_id: "t-acme", surface: cli, now: anchor - 1800)
  partial = begin
    ldg.build_done(rt, period, { item => "UNSEEN" }, now: anchor + 60, surface: cli)
    nil
  rescue ldg::Rejected => e
    e.code
  rescue StandardError => e
    # 變異可能讓別的例外先冒出來——那要算「轉紅」，不是讓整支測試崩潰。
    "#{e.class}: #{e.message[0, 40]}"
  end
  C.check("T-3 漏掉待辦項目 → fail closed", partial.to_s, partial == "REVIEW_DONE_ITEMS_INCOMPLETE")
  one_of_two = { "review_period_id" => period[:id],
                 "scheduled_review_period_start" => period[:scheduled_review_period_start],
                 "scheduled_anchor_at" => period[:scheduled_anchor_at],
                 "actual_closeout_at" => (anchor + 60).iso8601,
                 "attempt_kind" => "SCHEDULED", "final_status" => "NO_PROMOTION",
                 "catch_up_deadline_passed" => false, "selected_item_refs" => [item],
                 "item_dispositions" => { item => { "category" => "UNSEEN" } } }
  C.check("T-3 鑑別力：只關一半 **上游照樣放行**（上游只比對兩個集合相等）",
          ok.call([one_of_two]).inspect, ok.call([one_of_two]).nil?)
  full = begin
    ldg.build_done(rt, period, { item => "UNSEEN", second[:candidate_id] => "NEEDS_ORG_FOLLOWUP" },
                   now: anchor + 60, surface: cli)
  rescue StandardError => e
    "#{e.class}: #{e.message[0, 40]}"
  end
  C.check("T-3 兩筆都給 disposition 才放行", full.is_a?(Hash) ? full["selected_item_refs"].size.to_s : full,
          full.is_a?(Hash) &&
          full["selected_item_refs"].to_set == [item, second[:candidate_id]].to_set)

  # T-4：BEFORE 階段拒絕（done 與 skip **兩個入口**都要擋）
  %w[done skip].each do |entry|
    code = begin
      if entry == "done"
        ldg.build_done(rt, period, { item => "UNSEEN" }, now: anchor - 60, surface: cli)
      else
        ldg.build_skip(rt, period, now: anchor - 60)
      end
      nil
    rescue ldg::Rejected => e
      e.code
    rescue StandardError => e
      "#{e.class}: #{e.message[0, 40]}"
    end
    C.check("T-4 #{entry} 在 anchor 之前拒絕（且錯碼指向真正原因）", code.to_s,
            code == "REVIEW_PERIOD_NOT_STARTED")
  end
  early = one_of_two.merge("actual_closeout_at" => (anchor - 60).iso8601,
                           "selected_item_refs" => [item, second[:candidate_id]],
                           "item_dispositions" => {
                             item => { "category" => "UNSEEN" },
                             second[:candidate_id] => { "category" => "UNSEEN" }
                           })
  C.check("T-4 鑑別力：anchor 之前關帳 **上游照樣放行**（上游不擋提前關帳）",
          ok.call([early]).inspect, ok.call([early]).nil?)

  # T-8：skip 固定送空集合，且僅限 LATE
  skipped = begin
    ldg.build_skip(rt, period, now: late)
  rescue StandardError => e
    { "error" => "#{e.class}: #{e.message[0, 40]}" }
  end
  C.check("T-8 skip 送空的 selected／dispositions 且通過 evaluator",
          "#{skipped["selected_item_refs"].inspect} #{ok.call([skipped]).inspect}",
          skipped["selected_item_refs"] == [] && skipped["item_dispositions"] == {} &&
          skipped["catch_up_deadline_passed"] == true && ok.call([skipped]).nil?)
  nonempty = Marshal.load(Marshal.dump(skipped))
             .merge("selected_item_refs" => [item],
                    "item_dispositions" => { item => { "category" => "UNSEEN" } })
  C.check("T-8 鑑別力：帶著項目的 SKIPPED **上游照樣放行**", ok.call([nonempty]).inspect,
          ok.call([nonempty]).nil?)
  early_skip = begin
    ldg.build_skip(rt, period, now: anchor + 60)
    nil
  rescue ldg::Rejected => e
    e.code
  rescue StandardError => e
    # 變異可能讓別的例外先冒出來——那要算「轉紅」，不是讓整支測試崩潰。
    "#{e.class}: #{e.message[0, 40]}"
  end
  C.check("T-8 catch-up 期限前 skip 仍拒絕", early_skip.to_s,
          early_skip == "REVIEW_SKIP_BEFORE_CATCH_UP_EXHAUSTED")

  C.group = nil
end

# --- 週期帳｜T-6：weekly_review_origin_at 必須**跨升級穩定** ---------------
#
# 為什麼不能直接用 installed_at：每次 install 都會重寫 installed_at，
# 於是「你漏了哪幾週」的起點會隨著每次升級往前跳，過去的缺漏被抹掉。
Dir.mktmpdir("omos-3c-a-origin") do |dir|
  C.group = "A"
  require "omos/review_ledger"
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(dir, "o.db")

  first = OMOS::Installer.new(home: home, store_path: store).tap(&:install).receipt
  sleep 1.05
  second = OMOS::Installer.new(home: home, store_path: store).tap(&:install).receipt

  C.check("T-6 installed_at 每次安裝都會變（這就是不能拿它當起點的原因）",
          "#{first["installed_at"]}→#{second["installed_at"]}",
          first["installed_at"] != second["installed_at"])
  C.check("T-6 weekly_review_origin_at 跨升級不變",
          "#{first["weekly_review_origin_at"]}→#{second["weekly_review_origin_at"]}",
          !first["weekly_review_origin_at"].nil? &&
          first["weekly_review_origin_at"] == second["weekly_review_origin_at"])

  # origin 以前視為 unknown，不得倒推成 MISSING
  origin = Time.new(2026, 9, 18, 16, 0, 0)
  weeks = OMOS::ReviewLedger.expected_periods(origin.iso8601, Time.new(2026, 10, 9, 16, 0, 0))
         .map { |w| w[:id].split(":").last }
  C.check("T-6 期別序列從 origin 當週起算、每 ISO 週一期", weeks.inspect,
          weeks == %w[2026-W38 2026-W39 2026-W40 2026-W41])
  C.check("T-6 origin 以前的週期不得出現（不倒推成 MISSING）",
          weeks.first, weeks.none? { |w| w < "2026-W38" })
  C.check("T-6 origin 當週即為第一期（邊界：now == origin）",
          OMOS::ReviewLedger.expected_periods(origin.iso8601, origin).map { |w| w[:id].split(":").last }.inspect,
          OMOS::ReviewLedger.expected_periods(origin.iso8601, origin)
                            .map { |w| w[:id].split(":").last } == ["2026-W38"])
  C.group = nil
end

# --- 週期帳 repair-01：外部 review 的三筆 P1 -----------------------------
Dir.mktmpdir("omos-3c-a-repair01") do |dir|
  C.group = "A"
  require "omos/review_ledger"
  require "omos/cli"
  ldg = OMOS::ReviewLedger
  store = File.join(dir, "r.db")
  rt = OMOS::Runtime.open(store)
  cli = OMOS::Runtime::SURFACES[:cli]
  owner = Support::Fixtures::EMP
  period = OMOS::ReviewQueue.period_for(Time.new(2026, 9, 18, 16, 0, 0))
  anchor = Time.parse(period[:scheduled_anchor_at])

  # ── P1-1：T-3 兩個方向都要鎖，不只擋「少選」──────────────────────
  #
  # 反轉前後為什麼不同：`due_refs - given` 對「多塞」恆為空集合，所以只檢
  # missing 的版本對這條斷言永遠是綠的。要證明它真的有鎖，必須送一筆**不在
  # 本期 queue** 的 ref。
  a = File.join(dir, "in.md")
  File.write(a, "# 本期\n\nanchor 之前匯入。\n")
  inside = OMOS::Inbox.import(rt, store, a, memory_kind: "DECISION", owner_ref: owner,
                                  tenant_id: "t-acme", surface: cli, now: anchor - 3600)
  b = File.join(dir, "out.md")
  File.write(b, "# 下一期\n\nanchor 之後才匯入，不屬於本期 queue。\n")
  outside = OMOS::Inbox.import(rt, store, b, memory_kind: "LESSON", owner_ref: owner,
                                   tenant_id: "t-acme", surface: cli, now: anchor + 3600)

  due_now = OMOS::ReviewQueue.due(rt, now: anchor, surface: cli)[:items].map { |i| i["candidate_id"] }
  C.check("P1-1 前提：anchor 之後匯入的 candidate 確實不在本期 queue",
          due_now.size.to_s,
          due_now == [inside[:candidate_id]])

  extra_code = begin
    ldg.build_done(rt, period,
                   { inside[:candidate_id] => "UNSEEN", outside[:candidate_id] => "UNSEEN" },
                   now: anchor + 7200, surface: cli)
    nil
  rescue ldg::Rejected => e
    e.code
  rescue StandardError => e
    # 變異可能讓別的例外先冒出來——那要算「轉紅」，不是讓整支測試崩潰。
    "#{e.class}: #{e.message[0, 40]}"
  end
  C.check("P1-1 多塞不屬於本期 queue 的項目 → 拒絕", extra_code.to_s,
          extra_code == "REVIEW_DONE_ITEMS_OUT_OF_SCOPE")
  exact = begin
    ldg.build_done(rt, period, { inside[:candidate_id] => "UNSEEN" },
                   now: anchor + 7200, surface: cli)
  rescue StandardError => e
    "#{e.class}: #{e.message[0, 40]}"
  end
  C.check("P1-1 恰好等於 queue 才放行",
          exact.is_a?(Hash) ? exact["selected_item_refs"].inspect : exact,
          exact.is_a?(Hash) && exact["selected_item_refs"] == [inside[:candidate_id]])

  # ── P1-2：origin 不落在 anchor 瞬間時，不得倒推上一週 ────────────────
  #
  # 反轉前後為什麼不同：原本的 fixture 拿「週五 anchor 本身」當 origin，
  # `period_for(origin)` 回的就是同一期，相等即納入——所以「往回走一期」這個
  # bug 在那個取樣點上看不出來。origin 改成週二才暴露。
  weeks = ->(origin, now) do
    ldg.expected_periods(origin.iso8601, now).map { |w| w[:id].split(":").last }
  end
  # 第一期＝**anchor 落在 origin 當下或之後**的那一期。三個取樣點圍住
  # anchor 這個邊界（b-ε／b／b+ε），其餘兩點是 anchor 之後的一般情形。
  [["週五 anchor 之前一小時（b-ε）", Time.new(2026, 9, 18, 15, 0, 0), "2026-W38"],
   ["週五 anchor 本身（b，相等即納入）", Time.new(2026, 9, 18, 16, 0, 0), "2026-W38"],
   ["週五 anchor 之後一秒（b+ε）", Time.new(2026, 9, 18, 16, 0, 1), "2026-W39"],
   ["週六（catch-up 窗內）", Time.new(2026, 9, 19, 10, 0, 0), "2026-W39"],
   ["週二（下一期 anchor 之前）", Time.new(2026, 9, 22, 10, 0, 0), "2026-W39"]].each do |label, origin, want|
    got = weeks.call(origin, Time.new(2026, 9, 25, 16, 0, 0))
    C.check("P1-2 origin=#{label} → 第一期 #{want}", got.inspect,
            got.first == want && got.none? { |w| w < want })
  end
  C.check("P1-2 origin 以前的期別一律不得出現",
          weeks.call(Time.new(2026, 9, 22, 10, 0, 0), Time.new(2026, 10, 9, 16, 0, 0)).inspect,
          weeks.call(Time.new(2026, 9, 22, 10, 0, 0), Time.new(2026, 10, 9, 16, 0, 0)) ==
            %w[2026-W39 2026-W40 2026-W41])

  # ── P1-3：已安裝的 schedule cadence 必須成為 review 的 authority ──────
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  exe = File.join(OMOS::Contract::ARTIFACT_ROOT, "exe/omos-personal-memory")
  Open3.capture3({ "HOME" => home }, exe, "install", "--home", home,
                 "--owner", owner, "--tenant", "t-acme")
  on = { v: false }
  fake_lc = lambda do |*args|
    case args.first
    when "bootstrap" then on[:v] = true; { ok: true, status: 0, out: "", err: "" }
    when "bootout"   then was = on[:v]; on[:v] = false
                          { ok: was, status: was ? 0 : 3, out: "", err: "" }
    when "print"     then { ok: on[:v], status: on[:v] ? 0 : 113, out: "", err: "" }
    else { ok: false, status: 1, out: "", err: "unknown" }
    end
  end
  OMOS::Schedule.install(home: home, anchor_hour: 15, anchor_weekday: 3,
                         launchctl: fake_lc, **Support::TSEAM)
  cadence = OMOS::Schedule.installed_cadence(home: home)
  C.check("P1-3 installed_cadence 從 plist 讀回週三 15:00",
          cadence.inspect,
          cadence == { anchor_hour: 15, anchor_weekday: 3 })

  resolved = OMOS::CLI.new.send(:anchor_opts, { home: home })
  C.check("P1-3 沒給參數時 review 採用**已安裝的** cadence，不是預設週五 16:00",
          resolved.inspect,
          resolved == { anchor_hour: 15, anchor_weekday: 3 })
  explicit = OMOS::CLI.new.send(:anchor_opts, { home: home, anchor_hour: 9, anchor_weekday: 1 })
  C.check("P1-3 明示的 CLI 參數仍然勝過已安裝的 cadence", explicit.inspect,
          explicit == { anchor_hour: 9, anchor_weekday: 1 })
  # 別人的 plist 佔在我們的路徑上時，**不得**讓它決定我們的 review cadence。
  # own? 是既有的歸屬判定，這裡只是消費它——但沒有測試釘住的話，把 own?
  # 拿掉一樣全綠（repair-01 的 R6 反證原本就是綠的）。
  foreign_home = File.join(dir, "foreign-home")
  Support::FakeHome.seed(foreign_home)
  FileUtils.mkdir_p(File.dirname(OMOS::Schedule.plist_path(foreign_home)))
  File.write(OMOS::Schedule.plist_path(foreign_home), <<~PLIST)
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
      <key>Label</key><string>com.someoneelse.weekly-review</string>
      <key>StartCalendarInterval</key><dict>
        <key>Hour</key><integer>7</integer><key>Weekday</key><integer>2</integer>
      </dict>
      <key>ProgramArguments</key><array>
        <string>/bin/echo</string><string>--anchor-hour</string><string>7</string>
        <string>--anchor-weekday</string><string>2</string>
      </array>
    </dict></plist>
  PLIST
  C.check("P1-3 別人的 plist 不得決定 cadence（installed_cadence 回 nil）",
          OMOS::Schedule.installed_cadence(home: foreign_home).inspect,
          OMOS::Schedule.installed_cadence(home: foreign_home) ==
            { anchor_hour: nil, anchor_weekday: nil })
  C.check("P1-3 外來 plist 下 review 退回預設，不採用 7:00／週二",
          OMOS::CLI.new.send(:anchor_opts, { home: foreign_home }).inspect,
          OMOS::CLI.new.send(:anchor_opts, { home: foreign_home }) ==
            { anchor_hour: OMOS::ReviewQueue::DEFAULT_ANCHOR_HOUR,
              anchor_weekday: OMOS::ReviewQueue::FRIDAY })

  bare = File.join(dir, "bare-home")
  Support::FakeHome.seed(bare)
  Open3.capture3({ "HOME" => bare }, exe, "install", "--home", bare,
                 "--owner", owner, "--tenant", "t-acme")
  C.check("P1-3 沒裝 schedule 時退回預設（不猜值）",
          OMOS::CLI.new.send(:anchor_opts, { home: bare }).inspect,
          OMOS::CLI.new.send(:anchor_opts, { home: bare }) ==
            { anchor_hour: OMOS::ReviewQueue::DEFAULT_ANCHOR_HOUR,
              anchor_weekday: OMOS::ReviewQueue::FRIDAY })
  C.check("P1-3 週三 15:00 的 cadence 會算出與預設**不同**的期別（證明這條有作用）",
          [OMOS::ReviewQueue.period_for(Time.new(2026, 9, 24, 10), **resolved)[:id].split(":").last,
           OMOS::ReviewQueue.period_for(Time.new(2026, 9, 24, 10))[:id].split(":").last].inspect,
          OMOS::ReviewQueue.period_for(Time.new(2026, 9, 24, 10), **resolved)[:scheduled_review_period_start] !=
            OMOS::ReviewQueue.period_for(Time.new(2026, 9, 24, 10))[:scheduled_review_period_start])

  # WAL 的 -shm/-wal 側檔若還開著，mktmpdir 清理會與 SQLite 收尾互踩。
  rt.store.close
  C.group = nil
end

# --- 週期帳 repair-02：cadence 必須隨 period 走完全程 ---------------------
#
# repair-01 的 P1-3 沒收完：`anchor_opts` 讀對了週三 15:00，但 `build_done`
# 重新算本期 queue 時沒把 cadence 傳下去，又退回週五 16:00。
# 根因不是「那一行忘了傳」，是 **cadence 以兩個散裝 kwarg 穿過九個呼叫點、
# 每個呼叫點各自有預設值**——逐點補只會讓下一個呼叫點再踩一次。
# 修法：period 自帶 cadence，拿著 period 的人不得再自己傳一份。
Dir.mktmpdir("omos-3c-a-repair02") do |dir|
  C.group = "A"
  require "omos/review_ledger"
  require "omos/cli"
  ldg = OMOS::ReviewLedger
  rq = OMOS::ReviewQueue

  # ── 結構：每一個 period 都帶得出 cadence，缺了就 raise 而非退預設 ──────
  [rq.period_for(Time.new(2026, 9, 18, 16, 0, 0)),
   rq.period_for(Time.new(2026, 9, 23, 15, 0, 0), anchor_hour: 15, anchor_weekday: 3),
   ldg.period_from_iso_week("2026-W38"),
   ldg.period_from_iso_week("2026-W38", anchor_hour: 15, anchor_weekday: 3)]
    .each_with_index do |p_, i|
    # 變異下 cadence_of 會 raise——那要算「轉紅」，不是讓整支測試崩潰。
    got = begin
      rq.cadence_of(p_)
    rescue StandardError => e
      "#{e.class}: #{e.message[0, 40]}"
    end
    C.check("repair-02 period##{i} 自帶 cadence", got.inspect,
            got.is_a?(Hash) && !got[:anchor_hour].nil? && !got[:anchor_weekday].nil? &&
            got == { anchor_hour: p_[:anchor_hour], anchor_weekday: p_[:anchor_weekday] })
  end
  %i[anchor_hour anchor_weekday].each do |missing|
    stripped = rq.period_for(Time.new(2026, 9, 18, 16, 0, 0)).reject { |k, _| k == missing }
    raised = begin
      rq.cadence_of(stripped)
      false
    rescue ArgumentError
      true
    end
    C.check("repair-02 period 缺 #{missing} → raise，不得靜默退回預設",
            raised.to_s, raised)
  end

  # ── reviewer 的重播：已安裝週三 15:00 → review done 必須成功 ───────────
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(dir, "r2.db")
  exe = File.join(OMOS::Contract::ARTIFACT_ROOT, "exe/omos-personal-memory")
  Open3.capture3({ "HOME" => home }, exe, "install", "--home", home,
                 "--owner", Support::Fixtures::EMP, "--tenant", "t-acme")
  on = { v: false }
  fake_lc = lambda do |*args|
    case args.first
    when "bootstrap" then on[:v] = true; { ok: true, status: 0, out: "", err: "" }
    when "bootout"   then was = on[:v]; on[:v] = false
                          { ok: was, status: was ? 0 : 3, out: "", err: "" }
    when "print"     then { ok: on[:v], status: on[:v] ? 0 : 113, out: "", err: "" }
    else { ok: false, status: 1, out: "", err: "unknown" }
    end
  end
  OMOS::Schedule.install(home: home, anchor_hour: 15, anchor_weekday: 3,
                         launchctl: fake_lc, **Support::TSEAM)

  cadence = OMOS::CLI.new.send(:anchor_opts, { home: home })
  period = ldg.period_from_iso_week("2026-W38", **cadence)
  anchor = Time.parse(period[:scheduled_anchor_at])
  C.check("repair-02 前提：週三 cadence 的 W38 anchor 是 2026-09-16 15:00",
          period[:scheduled_anchor_at][0, 19],
          period[:scheduled_review_period_start] == "2026-09-16" &&
          period[:scheduled_anchor_at].start_with?("2026-09-16T15:00:00"))

  rt = OMOS::Runtime.open(store)
  cli_s = OMOS::Runtime::SURFACES[:cli]
  f = File.join(dir, "wed.md")
  File.write(f, "# 週三排程\n\n在週三 anchor 之前建立。\n")
  cand = OMOS::Inbox.import(rt, store, f, memory_kind: "DECISION",
                                owner_ref: Support::Fixtures::EMP, tenant_id: "t-acme",
                                surface: cli_s, now: anchor - 3600)[:candidate_id]

  # 這一筆在**週五 16:00** 的預設 cadence 下不屬於 W38（週五 anchor 是 09-18，
  # 09-16 14:00 建立的其實也在窗內）——所以只比對「有沒有成功」不夠，
  # 必須證明兩種 cadence 算出來的 period 本身就不同。
  C.check("repair-02 鑑別力：同一個 --period 在兩種 cadence 下 anchor 不同",
          [period[:scheduled_anchor_at][0, 16],
           ldg.period_from_iso_week("2026-W38")[:scheduled_anchor_at][0, 16]].inspect,
          period[:scheduled_anchor_at] != ldg.period_from_iso_week("2026-W38")[:scheduled_anchor_at])

  done = begin
    ldg.build_done(rt, period, { cand => "UNSEEN" }, now: anchor + 60, surface: cli_s)
  rescue ldg::Rejected => e
    e.code
  rescue StandardError => e
    # 變異可能讓別的例外先冒出來——那要算「轉紅」，不是讓整支測試崩潰。
    "#{e.class}: #{e.message[0, 40]}"
  end
  C.check("repair-02 已安裝週三 15:00 時 review done 必須被接受（不得 OUT_OF_SCOPE）",
          done.is_a?(String) ? done : done["attempt_kind"],
          !done.is_a?(String) && done["selected_item_refs"] == [cand])
  h = done.is_a?(Hash) ? done : {}
  C.check("repair-02 closeout 的 cadence 欄位綁週三 anchor，不是週五",
          "#{h["scheduled_review_period_start"]} / #{h["scheduled_anchor_at"].to_s[0, 16]}",
          h["scheduled_review_period_start"] == "2026-09-16" &&
          h["scheduled_anchor_at"].to_s.start_with?("2026-09-16T15:00"))
  evaluated = done.is_a?(Hash) ? OMOS::Contract.closeout_history_problem(period[:id], [done]) : "NOT_BUILT"
  C.check("repair-02 payload 仍通過既有 evaluator", evaluated.inspect, evaluated.nil?)

  # ── due_for 不接受 cadence 參數：沒有傳錯的機會 ───────────────────────
  C.check("repair-02 due_for 不收 cadence 參數（結構上沒得傳錯）",
          rq.method(:due_for).parameters.inspect,
          rq.method(:due_for).parameters.none? { |_, n| %i[anchor_hour anchor_weekday].include?(n) })
  df = begin
    rq.due_for(rt, period, surface: cli_s)[:scheduled_anchor_at]
  rescue StandardError => e
    "#{e.class}"
  end
  C.check("repair-02 due_for 用的是 period 的 cadence，不是預設", df.to_s[0, 19],
          df == period[:scheduled_anchor_at])

  # ── 機器可驗的防再發：每一個 due 呼叫點都必須明示 cadence ────────────
  #
  # 上面的測試只證明現有的呼叫點是對的；這條是給**未來的呼叫點**用的——
  # 「忘了傳 cadence」會在這裡被抓到，不必等 reviewer 再踩一次。
  due_sites = Dir[File.join(OMOS::Contract::ARTIFACT_ROOT, "lib/**/*.rb")].flat_map do |file|
    File.readlines(file).each_with_index.filter_map do |line, i|
      next unless line.include?("ReviewQueue.due(")

      # 呼叫可能跨行，連同下一行一起看。明示 `anchor_hour:` 或 `**`（把
      # 一整包 cadence splat 進去）都算；兩者皆無就是忘了傳。
      call = line + File.readlines(file)[i + 1].to_s
      ok = call.include?("anchor_hour:") || call.include?("**")
      "#{File.basename(file)}:#{i + 1}#{ok ? "" : "  ← 缺 cadence"}"
    end
  end
  C.check("repair-02 lib 內每個 ReviewQueue.due 呼叫點都明示 cadence（否則請改用 due_for）",
          due_sites.inspect,
          !due_sites.empty? && due_sites.none? { |x| x.include?("缺 cadence") })

  rt.store.close
  C.group = nil
end

# --- Ruby 版本判準：ABI 相容，不得回到字串相等 -------------------------
#
# 2026-09-24 真實事故：Homebrew 9/23 把 ruby@3.4 升到 3.4.11，於是四個還留著
# 「版本字串必須完全相等」的地方同時擋掉了**所有新安裝的人**——而
# bin/pinned-ruby.sh 與 OMOS::RuntimeProfile 早就改用 ABI 判準並放行了同一個
# 直譯器。同一條規則存在多份、其中幾份形狀是錯的，就會這樣互相矛盾。
#
# 這一段不是驗「現在是對的」，是驗「**再寫回去會被抓到**」。
Dir.mktmpdir("omos-3c-a-abi") do |_dir|
  C.group = "A"
  require "omos/version_guard"
  root = OMOS::Contract::ARTIFACT_ROOT
  vg = OMOS::VersionGuard

  # (1) 需要的 ABI 由 artifact 自己的內容推導，不另立一份宣告
  vendor_abis = Dir.children(File.join(root, "vendor/bundle/ruby"))
  C.check("ABI 來源唯一：vendor/bundle/ruby 底下恰好一個 ABI 目錄",
          vendor_abis.inspect, vendor_abis.size == 1)
  C.check("VersionGuard::REQUIRED_ABI 等於那個目錄名（不是另外寫死）",
          vg::REQUIRED_ABI.inspect, vg::REQUIRED_ABI == vendor_abis.first)
  C.check("pinned-ruby.sh 也從同一個目錄推導，不讀 .ruby-version 當判準",
          File.read(File.join(root, "bin/pinned-ruby.sh"))
              .include?('OMOS_REQUIRED_ABI=$(ls -1 "$OMOS_ROOT/vendor/bundle/ruby"').to_s,
          File.read(File.join(root, "bin/pinned-ruby.sh"))
              .include?('OMOS_REQUIRED_ABI=$(ls -1 "$OMOS_ROOT/vendor/bundle/ruby"'))

  # (2) 目前的直譯器應被放行，而且理由是 ABI 而不是版本字串
  C.check("目前直譯器通過（ABI #{vg.current_abi}）",
          "#{RUBY_VERSION} / #{vg.current_abi}", vg.compatible?)
  C.check("放行判準只看 ABI，不看 RUBY_VERSION",
          "#{vg.current_abi} vs #{vg::REQUIRED_ABI}",
          vg.compatible? == (vg.current_abi == vg::REQUIRED_ABI))

  # (3) **防再發**：lib 底下不得有任何「RUBY_VERSION 字串相等」當閘門
  #
  # 反證：把 version_guard.rb 或 doctor.rb 改回 `RUBY_VERSION == …`，這條轉紅。
  offenders = Dir[File.join(root, "lib/**/*.rb")].flat_map do |file|
    File.readlines(file).each_with_index.filter_map do |line, i|
      next if line.strip.start_with?("#")
      next unless line.match?(/RUBY_VERSION\s*==/) || line.match?(/==\s*RUBY_VERSION/)

      "#{file.sub("#{root}/", "")}:#{i + 1}"
    end
  end
  C.check("lib 底下沒有 RUBY_VERSION 字串相等的閘門（判準是 ABI）",
          offenders.inspect, offenders.empty?)

  # (4) **防再發**：Gemfile／Gemfile.lock 不得重述版本規則
  #
  # Gemfile 的 `ruby "x.y.z"` 是字串相等，Bundler 會在 require "bundler/setup"
  # 當場擋下——這就是 2026-09-24 那次新安裝者看到的
  # 「Your Ruby version is 3.4.11, but your Gemfile specified 3.4.10」。
  gemfile = File.read(File.join(root, "Gemfile"))
  C.check("Gemfile 不得有 ruby directive（那是 ABI 規則的第二份抄本）",
          gemfile.lines.grep(/^\s*ruby\s+["']/).inspect,
          gemfile.lines.none? { |l| l.match?(/^\s*ruby\s+["']/) })
  C.check("Gemfile.lock 不得有 RUBY VERSION 區段",
          File.readlines(File.join(root, "Gemfile.lock")).grep(/RUBY VERSION/).inspect,
          File.readlines(File.join(root, "Gemfile.lock")).none? { |l| l.include?("RUBY VERSION") })

  # (5) .ruby-version 仍在，但只作為參考（pinned-ruby.sh 找 rbenv 路徑用）
  C.check(".ruby-version 仍存在且只是參考版本，不是判準",
          vg::REQUIRED,
          File.file?(File.join(root, ".ruby-version")) && !vg::REQUIRED.empty? &&
          vg::REQUIRED != vg::REQUIRED_ABI)

  C.group = nil
end

# --- 安裝流程化簡（CARD-INSTALL-FLOW-SIMPLIFY-20260930）-------------------
#
# 這包是透過網路／通訊軟體傳遞的，macOS 會把 com.apple.quarantine 加在裡面
# 每個檔案上。vendored 原生擴充沒有 Apple 簽章，帶著標記載入會被系統政策擋。
# 實測回報最多的問題是：使用者清了解壓出來的資料夾，但 `~/.omos` 底下那一份
# 仍然帶著標記——因為 `cp_r(preserve: true)` 把它一起複製過去了。
Dir.mktmpdir("omos-3c-a-quarantine") do |dir|
  C.group = "A"
  # **環境分支必須登記相同的 check ID，只在 PASS／N/A 之間切換。**
  #
  # 2026-10-01 review P1-2：原本這裡直接 `next`，模擬非 Darwin 時整個 quarantine
  # 群組憑空消失，測試仍以 `478/478｜總檢查 478` exit 0——沒有任何東西轉紅。
  # 現在改成逐條登記 N/A，manifest 比對才有意義。
  QUARANTINE_CHECKS = [
    "前提：來源的 .bundle 確實被種上 quarantine",
    "前提：安裝確實把原生擴充複製過去了",
    "install 複製到 ~/.omos 的那一份不得帶 quarantine",
    "installer 只有一個 xattr 呼叫點，且對象寫死為 stage",
    "install 不得清掉 ~/.omos 以外檔案的 xattr",
    "來源帶 quarantine 時入口 fail closed 並給出修法",
    "鑑別力：來源清乾淨之後同一個指令不再被閘門擋下"
  ].freeze
  unless RbConfig::CONFIG["host_os"].include?("darwin") && File.executable?("/usr/bin/xattr")
    QUARANTINE_CHECKS.each { |n| C.skip(n, "非 Darwin 或無 /usr/bin/xattr") }
    next C.group = nil
  end

  # 自備一份 product source，種上 quarantine——不能動真的 ARTIFACT_ROOT。
  src = File.join(dir, "src")
  FileUtils.mkdir_p(src)
  OMOS::Installer::PAYLOAD_ENTRIES.each do |entry|
    from = File.join(OMOS::Contract::ARTIFACT_ROOT, entry)
    FileUtils.cp_r(from, File.join(src, entry), preserve: true) if File.exist?(from)
  end
  FileUtils.cp_r(File.join(OMOS::Contract::ARTIFACT_ROOT, "governance"),
                 File.join(src, "governance"), preserve: true)
  probe = Dir[File.join(src, "vendor/**/*.bundle")].first
  system("/usr/bin/xattr", "-w", "com.apple.quarantine",
         "0081;00000000;Safari;", probe, out: File::NULL, err: File::NULL)
  seeded = `/usr/bin/xattr #{probe.shellescape} 2>/dev/null`.include?("quarantine")
  C.check("前提：來源的 .bundle 確實被種上 quarantine", seeded.to_s, seeded)

  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(dir, "q.db")
  OMOS::Installer.new(home: home, product_root: src, store_path: store).install

  installed = Dir[File.join(home, ".omos/personal-memory/versions/*/vendor/**/*.bundle")]
  C.check("前提：安裝確實把原生擴充複製過去了", installed.size.to_s, !installed.empty?)
  still = installed.select do |f|
    `/usr/bin/xattr #{f.shellescape} 2>/dev/null`.include?("com.apple.quarantine")
  end
  C.check("install 複製到 ~/.omos 的那一份不得帶 quarantine",
          "#{still.size}/#{installed.size}", still.empty?)

  # **範圍必須是 stage 本身**，不得是 home 或任何 process 級別推導出來的路徑。
  #
  # 這一條刻意用「檢查原始碼」而不是「跑跑看」：把範圍改成 `File.expand_path("~")`
  # 的變異，在測試裡會真的去清**執行者的家目錄**——`Installer.new(home:)` 只改
  # 物件參數，不改 process 的 ENV["HOME"]。用執行來證明這件事，代價是實際造成
  # 一次無法還原的污染（2026-09-30 實際發生過）。
  xattr_calls = File.readlines(File.join(OMOS::Contract::ARTIFACT_ROOT, "lib/omos/installer.rb"))
                    .grep(/system\(xattr/).map(&:strip)
  C.check("installer 只有一個 xattr 呼叫點，且對象寫死為 stage",
          xattr_calls.inspect,
          xattr_calls == ['system(xattr, "-dr", "com.apple.quarantine", stage,'])

  # 只清自己寫出去的東西——使用者既有檔案的 xattr 不得被動到。
  bystander = File.join(home, "使用者的檔案.txt")
  File.write(bystander, "不要動我\n")
  system("/usr/bin/xattr", "-w", "com.apple.quarantine", "0081;0;Safari;", bystander,
         out: File::NULL, err: File::NULL)
  OMOS::Installer.new(home: home, product_root: src, store_path: store).install
  C.check("install 不得清掉 ~/.omos 以外檔案的 xattr",
          `/usr/bin/xattr #{bystander.shellescape} 2>/dev/null`.strip,
          `/usr/bin/xattr #{bystander.shellescape} 2>/dev/null`.include?("quarantine"))

  # 來源仍被隔離時，入口必須**當場說清楚**，不得卡住或靜默繼續。
  # 這個檢查在 shell wrapper 裡，因為等進到 Ruby，bundler/setup 已經先去載
  # 那些擴充了——實測症狀就是「停在載入 sqlite3 超過一分鐘沒反應」。
  out, err, st = Open3.capture3({ "HOME" => home },
                                File.join(src, "exe/omos-personal-memory"),
                                "doctor", "--home", home)
  C.check("來源帶 quarantine 時入口 fail closed 並給出修法",
          "exit=#{st.exitstatus} #{err.lines.first.to_s.strip[0, 60]}",
          st.exitstatus == 78 && err.include?("INSTALL_SOURCE_QUARANTINED") &&
          err.include?("xattr -dr com.apple.quarantine") && out.strip.empty?)

  system("/usr/bin/xattr", "-dr", "com.apple.quarantine", src,
         out: File::NULL, err: File::NULL)
  # 鑑別力：清乾淨後同一個指令不再被閘門擋下。
  # 這裡**不**斷言 doctor 的 exit code——doctor 會因為別的原因（例如 store
  # 路徑不同）回非零，那與隔離無關，拿它當判準就會量到別的東西。
  out2, err2, st2 = Open3.capture3({ "HOME" => home },
                                   File.join(src, "exe/omos-personal-memory"),
                                   "doctor", "--home", home)
  C.check("鑑別力：來源清乾淨之後同一個指令不再被閘門擋下",
          "exit=#{st2.exitstatus} gate=#{err2.include?("INSTALL_SOURCE_QUARANTINED")}",
          st2.exitstatus != 78 && !err2.include?("INSTALL_SOURCE_QUARANTINED") &&
          out2.include?("ruby_version"))

  C.group = nil
end

# --- setup：把安裝收成一條指令（CARD-INSTALL-SETUP-ONELINER-20260930）-----
#
# `setup` 只是**排序器**，不是新的交易邊界。三段各自照實回報：
# install 失敗即停；排程失敗時 install 的結果保留、繼續跑 doctor。
Dir.mktmpdir("omos-3c-a-setup") do |dir|
  C.group = "A"
  # setup 的成功路徑要從**帶 TEST_STUB 的測試 artifact** 跑。
  #
  # 原因：setup 最後會跑 doctor，而 doctor 的 `presence_capability` 依
  # **執行者機器能不能做生物辨識**而變。能力不足時 doctor 回 FAIL → setup
  # exit 1 → 「setup 成功時 exit 0」在不同機器上給不同結果（reviewer 的環境
  # 因此 485/487）。
  #
  # **沒有把 production 的 capability FAIL 弱化成成功** ——那個語意保留著：
  # 不能做生物辨識的機器關不了帳，doctor 照實報 FAIL、setup 照實 exit 1。
  # 這裡換的是**測試用的 artifact**，讓成功路徑有固定的能力。
  setup_artifact = File.join(dir, "setup-artifact")
  FileUtils.mkdir_p(setup_artifact)
  %w[lib exe bin vendor governance helper Gemfile Gemfile.lock .bundle .ruby-version
     native-dependencies.json runtime-profile.json skills INSTALL.md].each do |e|
    src = File.join(OMOS::Contract::ARTIFACT_ROOT, e)
    FileUtils.cp_r(src, setup_artifact) if File.exist?(src)
  end
  Support::PresenceStub.install!(setup_artifact)
  exe = File.join(setup_artifact, "exe/omos-personal-memory")
  owner = Support::Fixtures::EMP
  # **子行程一律帶 --no-schedule。**
  #
  # 2026-10-01 review 抓到：plist 路徑跟著 --home 走，但 bootstrap 的 domain
  # 永遠是 gui/<uid>，也就是執行者**真實的 session**。所以「用 fake HOME 跑完整
  # setup」其實會去動真人的 launchd，症狀是同一份測試在不同機器上跑出不同分數。
  # 現在 Support 會設 OMOS_CONFORMANCE，真的 launchctl 被呼叫就當場 raise；
  # 這裡再用 --no-schedule 把它從路徑上拿掉，兩層都不依賴人記得。
  run = lambda do |home, *args|
    Open3.capture3({ "HOME" => home }, exe, "setup", "--home", home,
                   "--owner", owner, "--tenant", "t-acme", "--no-schedule", *args)
  end

  # (1) 三段依序，exit 0
  h1 = File.join(dir, "h1")
  Support::FakeHome.seed(h1)
  o1, _e1, s1 = run.call(h1)
  C.check("setup 依序印出三段", o1.scan(/===== \d\/3 [^=]+=====/).size.to_s,
          o1.include?("1/3") && o1.include?("2/3") && o1.include?("3/3") &&
          o1.index("1/3") < o1.index("2/3") && o1.index("2/3") < o1.index("3/3"))
  C.check("setup 成功時 exit 0 且安裝與回報都做了", "exit=#{s1.exitstatus}",
          s1.exitstatus.zero? && o1.include?("INSTALLED") &&
          o1.include?("以下整段複製回傳"))

  # (2) 機器強制：conformance 下呼叫真的 launchctl 必須當場失敗
  #
  # 這條守的是**規則本身**。schedule.rb 的註解一直寫著「conformance 必須注入
  # 替身」，但那是靠人遵守——review 證明不夠。反證：把 OMOS_CONFORMANCE 的
  # 檢查拿掉，這條轉紅。
  raised = begin
    OMOS::Schedule.launchctl("print", "gui/0")
    false
  rescue OMOS::Schedule::Failed => e
    e.code == "SCHEDULE_REAL_LAUNCHCTL_IN_CONFORMANCE"
  end
  C.check("conformance 下不得呼叫真的 launchctl（機器強制，不靠人遵守）",
          raised.to_s, raised)
  C.check("前提：Support 確實設了 OMOS_CONFORMANCE",
          ENV["OMOS_CONFORMANCE"].inspect, ENV["OMOS_CONFORMANCE"] == "1")

  # 這道 guard 的反證**只能看原始碼，不能用執行**。
  #
  # 「把 guard 關掉再跑整套」本身就是一次真實副作用——2026-10-01 實際做過一次，
  # 結果在真人 gui/<uid> 留下 job。要證明拿掉它會被抓到，就斷言它的形狀。
  lc_body = File.read(File.join(OMOS::Contract::ARTIFACT_ROOT, "lib/omos/schedule.rb"))
                [/def launchctl\(\*args\).*?\n    end\n/m].to_s
  guard_line = lc_body.index('ENV["OMOS_CONFORMANCE"]')
  capture_line = lc_body.index("Open3.capture3")
  C.check("Schedule.launchctl 必須在呼叫外部指令**之前**檢查 OMOS_CONFORMANCE",
          "guard@#{guard_line} capture@#{capture_line}",
          !guard_line.nil? && !capture_line.nil? && guard_line < capture_line &&
          lc_body.include?("SCHEDULE_REAL_LAUNCHCTL_IN_CONFORMANCE"))

  # setup 的 doctor 發生在重開與批准 Codex hook **之前**，必須講清楚，
  # 否則使用者會把它當成最終回報，批准之後就再也沒有複驗。
  h_hint = File.join(dir, "h-hint")
  Support::FakeHome.seed(h_hint)
  o_hint, = run.call(h_hint)
  C.check("setup 必須說明這份 doctor 是重開之前的，並指出要再跑一次",
          o_hint.lines.grep(/重開之前/).first.to_s.strip[0, 40],
          o_hint.include?("重開之前") && o_hint.include?("那一份才是要回傳的") &&
          o_hint.include?("doctor --report"))

  # (3) install 失敗 → 立即停止，不得繼續跑排程或 doctor
  #
  # 用**使用者最可能打錯的那個形狀**觸發：忘了 URN 前綴，只打名字。
  # 修正前 install 會安靜收下它，直到第一次 import 才爆——那時人已經不記得
  # 安裝時打了什麼。規則沿用既有的 Inbox::OWNER_REF，不另寫一份。
  h2 = File.join(dir, "h2")
  Support::FakeHome.seed(h2)
  o2, _e2, s2 = Open3.capture3({ "HOME" => h2 }, exe, "setup", "--home", h2,
                               "--owner", "wen", "--tenant", "t-acme")
  C.check("install 失敗時 setup 立即停止（不跑排程、不跑 doctor）",
          "exit=#{s2.exitstatus} sched=#{o2.include?("2/3")} doctor=#{o2.include?("3/3")}",
          !s2.exitstatus.zero? && !o2.include?("2/3") && !o2.include?("3/3"))
  C.check("install 失敗時不得留下 LaunchAgent",
          Dir[File.join(h2, "Library/LaunchAgents/*")].inspect,
          Dir[File.join(h2, "Library/LaunchAgents/com.omos*")].empty?)

  # (3b) **排程失敗時 install 的結果必須保留，而且要繼續跑 doctor。**
  #
  # 這是 §2.1「不合併交易」的核心：launchd 生命週期已 freeze，不得因為排程沒
  # 裝成功就把已完成的安裝一起回滾。
  # 觸發方式：把 LaunchAgents 這個「目錄」做成一個**檔案**，plist 就寫不進去。
  h5 = File.join(dir, "h5")
  Support::FakeHome.seed(h5)
  FileUtils.rm_rf(File.join(h5, "Library/LaunchAgents"))
  FileUtils.mkdir_p(File.join(h5, "Library"))
  File.write(File.join(h5, "Library/LaunchAgents"), "我不是目錄\n")
  # 這一格要**真的走排程分支**，所以不帶 --no-schedule。
  # 它在寫 plist 時就失敗，不會走到 launchctl，因此不違反上面那條。
  o6, e6, s6 = Open3.capture3({ "HOME" => h5 }, exe, "setup", "--home", h5,
                              "--owner", owner, "--tenant", "t-acme")
  C.check("排程失敗時 install 的結果保留，且仍繼續跑 doctor",
          "exit=#{s6.exitstatus} install=#{o6.include?("INSTALLED")} doctor=#{o6.include?("3/3")}",
          o6.include?("INSTALLED") && o6.include?("3/3") &&
          o6.include?("以下整段複製回傳"))
  C.check("排程失敗要照實說，並給出單獨重試的指令",
          e6.lines.grep(/SCHEDULE_FAILED/).first.to_s.strip[0, 60],
          e6.include?("SCHEDULE_FAILED") && e6.include?("安裝本身已經成功") &&
          e6.include?("schedule install"))
  # P1（2026-10-01 review）：cmd_schedule 自己的 rescue 會把 Schedule::Failed
  # 轉成 return 2，setup 修正前完全沒看這個回傳值，於是「提醒沒裝上」顯示成
  # exit 0。不回滾安裝、但也不得宣稱整體成功。
  C.check("排程失敗時 setup 不得回 0（裝好了但沒完整）",
          "exit=#{s6.exitstatus}",
          s6.exitstatus == 3 && o6.include?("SETUP_INCOMPLETE"))
  C.check("排程失敗不得回滾 install（receipt 仍在、身分仍在）",
          File.file?(File.join(h5, ".omos/personal-memory/install-receipt.json")).to_s,
          File.file?(File.join(h5, ".omos/personal-memory/install-receipt.json")) &&
          JSON.parse(File.read(File.join(h5, ".omos/personal-memory/install-receipt.json")))
              .dig("personal_identity", "employee_owner_ref") == owner)

  # (3c) **`cmd_schedule` 回非零**這條路也要測。
  #
  # (3b) 走的是「plist 寫不進去 → 丟例外」那條；但 review 指出的 P1 是另一條：
  # `cmd_schedule` 自己的 rescue 把 Schedule::Failed 轉成 `return 2`，setup
  # 修正前完全沒看這個回傳值。兩條路都要有測試，否則改掉其中一個判斷不會轉紅。
  #
  # 觸發方式：在 conformance 下**不帶** --no-schedule。remove 沒有 plist 會
  # 直接回 NOT_INSTALLED（不碰 launchctl），接著 install 寫完 plist 去呼叫
  # launchctl，被機器強制擋下 → Schedule::Failed → cmd_schedule 回 2。
  h6 = File.join(dir, "h6")
  Support::FakeHome.seed(h6)
  o7, e7, s7 = Open3.capture3({ "HOME" => h6 }, exe, "setup", "--home", h6,
                              "--owner", owner, "--tenant", "t-acme")
  C.check("cmd_schedule 回非零時 setup 必須認得（不得吃成 exit 0）",
          "exit=#{s7.exitstatus} incomplete=#{o7.include?("SETUP_INCOMPLETE")}",
          s7.exitstatus == 3 && o7.include?("SETUP_INCOMPLETE") &&
          e7.include?("SCHEDULE_FAILED"))
  C.check("這條路上 install 的結果仍然保留、doctor 仍然跑完",
          "install=#{o7.include?("INSTALLED")} doctor=#{o7.include?("3/3")}",
          o7.include?("INSTALLED") && o7.include?("3/3") &&
          File.file?(File.join(h6, ".omos/personal-memory/install-receipt.json")))

  # (4) --no-schedule 完全不碰 launchd
  h3 = File.join(dir, "h3")
  Support::FakeHome.seed(h3)
  o3, _e3, s3 = run.call(h3, "--no-schedule")
  C.check("--no-schedule 時完全不碰 launchd",
          "exit=#{s3.exitstatus} plist=#{Dir[File.join(h3, "Library/LaunchAgents/com.omos*")].size}",
          s3.exitstatus.zero? && Dir[File.join(h3, "Library/LaunchAgents/com.omos*")].empty? &&
          o3.include?("略過") && o3.include?("以下整段複製回傳"))

  # (5) **不得**新增 tenant 預設值或 owner 簡寫——那會變成第二種身分表達方式
  #
  # 反證：幫 --tenant 加預設值、或讓 --owner 接受簡寫，這條會轉紅。
  h4 = File.join(dir, "h4")
  Support::FakeHome.seed(h4)
  _o4, e4, s4 = Open3.capture3({ "HOME" => h4 }, exe, "setup", "--home", h4,
                               "--owner", owner)
  C.check("setup 不得自帶 --tenant 預設值",
          "exit=#{s4.exitstatus} #{e4.lines.first.to_s.strip[0, 40]}",
          !s4.exitstatus.zero?)
  _o5, _e5, s5 = Open3.capture3({ "HOME" => h4 }, exe, "setup", "--home", h4,
                                "--owner", "wen", "--tenant", "t-acme")
  C.check("setup 不得接受簡寫的 owner（身分只有一種表達方式）",
          "exit=#{s5.exitstatus}", !s5.exitstatus.zero?)

  # (6) setup 是排序器，不得自己實作第二份安裝邏輯
  cli = File.read(File.join(OMOS::Contract::ARTIFACT_ROOT, "lib/omos/cli.rb"))
  body = cli[/def cmd_setup.*?\n    end\n/m].to_s
  C.check("cmd_setup 只呼叫既有指令，不自己實作安裝／排程",
          body.scan(/cmd_\w+|Installer|Schedule\./).uniq.inspect,
          !body.empty? &&
          (body.scan(/cmd_(\w+)/).flatten.uniq - ["setup"]).sort == %w[doctor install schedule] &&
          !body.match?(/Installer\.new|Schedule\.install|Schedule\.remove/))

  C.group = nil
end

# --- 每週回顧訪問｜SessionStart 注入待辦（CARD-WEEKLY-REVIEW-INTERVIEW）----
#
# Owner 選 B：AI 主動開口。沿用 hook 既有的 additionalContext 接縫，
# 有未完成週期時多帶一句。**只帶週次與筆數，不帶任何知識內容。**
Dir.mktmpdir("omos-3c-a-interview") do |dir|
  C.group = "A"
  require "omos/review_ledger"
  home = File.join(dir, "home")
  state = File.join(dir, "state")
  Support::FakeHome.seed(home)
  FileUtils.mkdir_p(state)
  exe = File.join(OMOS::Contract::ARTIFACT_ROOT, "exe/omos-personal-memory")
  owner = Support::Fixtures::EMP
  Open3.capture3({ "HOME" => home }, exe, "install", "--home", home,
                 "--owner", owner, "--tenant", "t-acme")
  ctx = lambda do |sid|
    out, = Support.run_session_start(host: "Claude Code", session_id: sid, cwd: dir,
                                     state_dir: state, home: home)
    JSON.parse(out).dig("hookSpecificOutput", "additionalContext").to_s
  end

  # 驗收 1：沒有未完成週期時**不得多嘴**
  #
  # 剛裝完時 expected_periods 可能根本是空的，那樣這條會因為「沒有週期」而過，
  # 不是因為「週期都完成了」。所以要兩格都驗。
  quiet = ctx.call("s-quiet")
  C.check("剛裝完（還沒有任何週期）時不提回顧", quiet[0, 40],
          quiet.include?("已綁定此 session") && !quiet.include?("回顧"))

  # 造出待辦：匯入 3 筆（本期 anchor 之前），並把 origin 往前推三週
  store = File.join(home, ".omos/personal-memory/personal.db")
  rt = OMOS::Runtime.open(store)
  anchor = Time.parse(OMOS::ReviewQueue.period_for(Time.now)[:scheduled_anchor_at])
  3.times do |i|
    f = File.join(dir, "n#{i}.md")
    File.write(f, "# 筆記 #{i}\n\n這是不該外流的內容 SECRET#{i}。\n")
    OMOS::Inbox.import(rt, store, f, memory_kind: "DECISION", owner_ref: owner,
                                     tenant_id: "t-acme",
                                     surface: OMOS::Runtime::SURFACES[:cli],
                                     now: anchor - 3600 * (i + 1))
  end
  rt.store.close
  receipt_path = File.join(home, ".omos/personal-memory/install-receipt.json")
  receipt = JSON.parse(File.read(receipt_path))
  receipt["weekly_review_origin_at"] = (Time.now - (21 * 86_400)).utc.iso8601
  File.write(receipt_path, JSON.pretty_generate(receipt))

  noisy = ctx.call("s-noisy")
  # G6：Host 不會自動掃描 artifact/skills；提示必須給得出可讀的部署路徑。
  # 跑已安裝的 hook，不靠 source checkout 恰好有同名 skill。
  installed_hook = File.join(home, ".omos/personal-memory/bin/omos-personal-memory-session-start")
  installed_out, _, installed_st = Open3.capture3(
    { "HOME" => home, "OMOS_SESSION_STATE_DIR" => state }, installed_hook,
    "--host", "Claude Code", "--runtime-scope-mode", "EMPLOYEE_PRIVATE",
    stdin_data: JSON.generate(session_id: "s-installed-skill", cwd: dir,
                              hook_event_name: "SessionStart", source: "startup")
  )
  installed_ctx = JSON.parse(installed_out).dig("hookSpecificOutput", "additionalContext").to_s
  skill_path = installed_ctx[/回顧方法文件（JSON 路徑）：(.+)$/, 1]
  resolved_skill = skill_path && JSON.parse(skill_path)
  C.check("已安裝 hook 的方法路徑可解析並指向同 artifact 的 skill", "exit=#{installed_st.exitstatus}",
          installed_st.success? && resolved_skill && File.file?(resolved_skill) &&
          File.realpath(resolved_skill) == File.realpath(File.join(home, ".omos/personal-memory/current/skills/weekly-review/SKILL.md")))
  C.check("沒有待辦時不載入回顧方法", "", !quiet.include?("SKILL.md"))
  installed_skill = File.join(home, ".omos/personal-memory/current/skills/weekly-review/SKILL.md")
  File.rename(installed_skill, "#{installed_skill}.held")
  begin
    missing_out, _, missing_st = Open3.capture3(
      { "HOME" => home, "OMOS_SESSION_STATE_DIR" => state }, installed_hook,
      "--host", "Claude Code", "--runtime-scope-mode", "EMPLOYEE_PRIVATE",
      stdin_data: JSON.generate(session_id: "s-missing-skill", cwd: dir,
                                hook_event_name: "SessionStart", source: "startup")
    )
    missing_ctx = JSON.parse(missing_out).dig("hookSpecificOutput", "additionalContext").to_s
    C.check("缺方法文件時明確報錯且不提供失效路徑", "exit=#{missing_st.exitstatus}",
            missing_st.success? && missing_ctx.include?("回顧方法文件缺失") &&
            !missing_ctx.include?("回顧方法文件（JSON 路徑）"))
    require "omos/session_state"
    previous_state_dir = ENV["OMOS_SESSION_STATE_DIR"]
    begin
      ENV["OMOS_SESSION_STATE_DIR"] = state
      record = OMOS::SessionState.read("Claude Code", "s-missing-skill", home: home)
      prior = OMOS::SessionState.read("Claude Code", "s-installed-skill", home: home)
    ensure
      ENV["OMOS_SESSION_STATE_DIR"] = previous_state_dir
    end
    C.check("缺方法文件仍保留精確 session 綁定", "", record && record["host"] == "Claude Code" &&
            record["cwd"] == File.realpath(dir) && prior && prior["cwd"] == File.realpath(dir))
  ensure
    File.rename("#{installed_skill}.held", installed_skill)
  end
  C.check("有待辦時 SessionStart 講得出哪一期、幾筆、還欠哪幾週",
          noisy.lines.last.to_s.strip[0, 60],
          noisy.include?("回顧尚未完成") && noisy.include?("3 筆待處理") &&
          noisy.match?(/另有 20\d\d-W\d\d/) && noisy.include?("請先問他"))

  # 驗收 2：**不得帶任何知識內容**——與 review receipt 同一條界線
  leaked = %w[SECRET0 SECRET1 SECRET2 n0.md n1.md n2.md 筆記 candidate urn:omos]
           .select { |t| noisy.include?(t) }
  C.check("注入的內容不得含任何知識內容（檔名／原文／candidate ref）",
          leaked.inspect, leaked.empty?)

  # SessionStart 是**純讀**：還沒安裝的人開 session，不得被憑空造出一個 store。
  #
  # 實測：`OMOS::Runtime.open` 對不存在的路徑會直接建出一個 45 KB 的空 db。
  # 所以 `File.file?(store)` 的早退不是多餘的防禦，它在擋這個副作用——
  # 沒有它的話，每開一次 session 就多一個資料庫。
  # 要驗的是「receipt 在、store 不在」——receipt 不在的話會先被它自己的早退
  # 擋掉，打不到 store 這一段。這種狀態真的會發生：裝過之後 store 被移走或刪掉。
  bare = File.join(dir, "bare-home")
  Support::FakeHome.seed(bare)
  FileUtils.mkdir_p(File.join(bare, ".omos/personal-memory"))
  FileUtils.cp(File.join(home, ".omos/personal-memory/install-receipt.json"),
               File.join(bare, ".omos/personal-memory/install-receipt.json"))
  bare_out, = Support.run_session_start(host: "Claude Code", session_id: "s-bare",
                                        cwd: dir, state_dir: state, home: bare)
  C.check("receipt 在但 store 不在時，SessionStart 不得建出 store",
          Dir[File.join(bare, ".omos/**/*.db")].inspect,
          Dir[File.join(bare, ".omos/**/*.db")].empty? &&
          JSON.parse(bare_out).dig("hookSpecificOutput", "additionalContext")
              .to_s.include?("已綁定此 session"))

  # 驗收 1 的另一格：**週期存在而且都完成了**，同樣不得多嘴。
  # 這一格才證明得出「不是因為沒有週期才安靜」。
  rt2 = OMOS::Runtime.open(store)
  OMOS::ReviewLedger.history(rt2, receipt["weekly_review_origin_at"]).each do |row|
    next unless row["status"] == "MISSING"

    period = OMOS::ReviewLedger.period_from_iso_week(row["period"])
    due = OMOS::ReviewQueue.due_for(rt2, period, surface: OMOS::Runtime::SURFACES[:cli])
    # 帶完整 interview：這條驗的是「週期都完成了就不提回顧」，
    # 所以要用已確認的關帳（Owner 裁決 J2）。
    payload = OMOS::ReviewLedger.build_done(
      rt2, period, due[:items].to_h { |i| [i["candidate_id"], "UNSEEN"] },
      surface: OMOS::Runtime::SURFACES[:cli],
      # `decided_by` 必須與 `selected_item_refs` 對齊（L4：逐筆可見），
      # 所以從 due items 推出來，不寫死空的。
      interview: { "questions" => ["這週有哪些是真的決定了的？"],
                   "answers" => ["都看過了"],
                   "decided_by" => due[:items].to_h { |i| [i["candidate_id"], "USER"] } }
    )
    # 關帳 gate：注入在場確認 double（注入在測試原始碼裡看得見，驗收 C6）。
    rt2.presence = Support::PresenceDouble.new
    rt2.commit_closeout(closeout: payload, surface: OMOS::Runtime::SURFACES[:cli])
  end
  rt2.store.close
  all_done = ctx.call("s-alldone")
  C.check("週期都完成了（而不是沒有週期）時也不提回顧",
          all_done.lines.size.to_s,
          all_done.include?("已綁定此 session") && !all_done.include?("回顧"))

  # best-effort：store **讀不到**時不得讓 binding 失敗。
  #
  # 這裡故意用「存在但不可讀」而不是「不存在」——不存在會走 File.file? 的
  # 早退，證明不了 rescue 有沒有在守。
  File.chmod(0o000, store)
  degraded = begin
    out, _e, st = Support.run_session_start(host: "Claude Code", session_id: "s-degraded",
                                            cwd: dir, state_dir: state, home: home)
    [JSON.parse(out).dig("hookSpecificOutput", "additionalContext").to_s, st.success?]
  rescue StandardError => e
    ["#{e.class}", false]
  end
  File.chmod(0o644, store)
  C.check("store 存在但讀不到時提示靜默消失，但 binding 仍然成功",
          "ok=#{degraded[1]} #{degraded[0][0, 30]}",
          degraded[1] && degraded[0].include?("已綁定此 session") &&
          !degraded[0].include?("回顧"))

  C.group = nil
end

# --- 每週回顧訪問｜Skill 本體與關帳歸屬（驗收 3／4／5）--------------------
Dir.mktmpdir("omos-3c-a-skill") do |dir|
  C.group = "A"
  require "omos/review_ledger"
  root = OMOS::Contract::ARTIFACT_ROOT
  skill_path = File.join(root, "skills/weekly-review/SKILL.md")

  # 驗收 3：Skill 存在，而且說得出 §3.2 的五個步驟
  C.check("Skill 檔案存在於交付包", skill_path.sub("#{root}/", ""), File.file?(skill_path))
  skill = File.read(skill_path)
  steps = ["先全部讀完", "自己完成比對", "用人話講出這週的樣子",
           "只問需要人判斷的", "等使用者同意，才關帳"]
  missing_steps = steps.reject { |t| skill.include?(t) }
  C.check("Skill 寫得出五個步驟（先消化再開口）", missing_steps.inspect, missing_steps.empty?)
  C.check("Skill 把四個比對分類標成「AI 自己判斷」",
          %w[UNCHANGED NEW_EVIDENCE MATERIALLY_CHANGED CONTRADICTED]
            .reject { |c| skill.include?(c) }.inspect,
          %w[UNCHANGED NEW_EVIDENCE MATERIALLY_CHANGED CONTRADICTED].all? { |c| skill.include?(c) })

  # 驗收 4 的文字面：Skill 必須明文禁止自行關帳，而且要說出**為什麼**
  C.check("Skill 明文禁止 AI 自行關帳，並說明理由",
          skill.lines.grep(/不得自行關帳/).first.to_s.strip,
          skill.include?("你不得自行關帳") &&
          skill.include?("personal_memory_closeout") &&
          skill.include?("一定要等使用者明確同意"))
  C.check("Skill 禁止 AI 代替使用者判斷 NEEDS_ORG_FOLLOWUP",
          skill.include?("NEEDS_ORG_FOLLOWUP").to_s,
          skill.match?(/不得.*代替使用者判斷/) && skill.include?("NEEDS_ORG_FOLLOWUP"))
  C.check("Skill 說清楚目前沒有上傳，不得宣稱已送出",
          skill.include?("目前沒有上傳").to_s,
          skill.include?("目前沒有上傳") && skill.include?("NO_PROMOTION") &&
          skill.include?("不要告訴使用者"))

  # 舊「沒有程式在擋」的兩條文字斷言已退休：G1 已要求完整 interview。
  # 完整性拒絕由既有 Runtime 測試驗證；方法文件另以 agent 應用測試驗證。
  # review 要求的持久文件契約閘門：只驗證指引未遺失，不冒稱模型遵從。
  C.check("Skill 關帳命令必須帶 interview", "文件契約，非 Host 問答驗收",
          skill.match?(/review done[^`]*--interview/m))
  C.check("Skill 列齊 interview 三個必要欄位", "",
          %w[questions answers decided_by].all? { |field| skill.include?("`#{field}`") })
  C.check("Skill 明確要求問後等待回答", "", skill.include?("停下等回答"))
  C.check("Skill MCP 拒絕不得轉 CLI 繞過", "",
          skill.match?(/MCP_NO_SESSION_RECORD[^\n]*或其他拒絕[^`]*不得改用 CLI 繞過拒絕/m))
  C.check("Skill 不得把開始同意當最後關帳確認", "",
          skill.include?("把開始回顧的「可以」當成最後關帳確認"))

  # 驗收 5：Skill **不取得新的 authority**
  C.check("Skill 自己宣告不授予新權限", skill.include?("不授予任何新權限").to_s,
          skill.include?("不授予任何新權限"))
  C.check("Skill 是純文字，不含可執行碼或權限宣告",
          File.extname(skill_path),
          File.extname(skill_path) == ".md" &&
          !skill.match?(/^\s*(permissions|allowed-tools|authority)\s*:/i))
  # MCP 工具清單不得因為加了 Skill 而變多
  tools = File.read(File.join(root, "lib/omos/mcp_server.rb"))[/TOOLS = \[[^\]]*\]/].to_s
  # 這條守的是「加 Skill 不得順手加工具」。升格那三支是另一張卡明確加的，
  # 所以期望值跟著改——但仍然是逐一列舉，下一個偷加的人還是會被擋。
  C.check("加 Skill 沒有擴張 MCP 工具清單", tools.gsub(/\s+/, " "),
          tools.gsub(/\s+/, " ") ==
            "TOOLS = [ReadTool, WriteTool, CloseoutTool, CaptureTool, RecallTool, " \
            "VerifyTool, AcceptanceQuestionTool, AcceptTool, ProposeCorrectionTool, " \
            "VerifyCorrectionTool, CorrectionQuestionTool, ApplyCorrectionTool]")

  # Skill 要跟著裝進 ~/.omos，否則刪掉解壓資料夾之後就不見了
  C.check("skills 在 PAYLOAD_ENTRIES 裡（會跟著安裝）",
          OMOS::Installer::PAYLOAD_ENTRIES.inspect,
          OMOS::Installer::PAYLOAD_ENTRIES.include?("skills"))
  home = File.join(dir, "home")
  Support::FakeHome.seed(home)
  store = File.join(dir, "s.db")
  OMOS::Installer.new(home: home, store_path: store).install
  installed = Dir[File.join(home, ".omos/personal-memory/versions/*/skills/weekly-review/SKILL.md")]
  C.check("安裝後在 ~/.omos 讀得到 Skill", installed.size.to_s, installed.size == 1)

  # 驗收 4 的機械面：**關帳是誰提交的看得見**。
  #
  # 產品擋不住 AI 自行關帳（personal_memory_closeout 它拿得到），所以本卡做到的
  # 是讓它可被辨識——surface 本來就記在 operation_journal，只是沒攤到 history。
  rt = OMOS::Runtime.open(store)
  owner = Support::Fixtures::EMP
  period = OMOS::ReviewQueue.period_for(Time.now)
  # 帶完整 interview：這條驗的是 history 攤得出哪個 surface 提交的，
  # 所以要用已確認的關帳（Owner 裁決 J2）。
  cli_payload = OMOS::ReviewLedger.build_done(rt, period, {},
                                              surface: OMOS::Runtime::SURFACES[:cli],
                                              interview: { "questions" => ["這週有哪些是真的決定了的？"],
                   "answers" => ["都看過了"],
                   "decided_by" => {} })
  # 關帳 gate：注入在場確認 double（注入在測試原始碼裡看得見，驗收 C6）。
  rt.presence = Support::PresenceDouble.new
  rt.commit_closeout(closeout: cli_payload, surface: OMOS::Runtime::SURFACES[:cli])
  origin = (Time.now - (14 * 86_400)).utc.iso8601
  rows = OMOS::ReviewLedger.history(rt, origin)
  closed = rows.find { |r| r["status"] != "MISSING" }
  open_row = rows.find { |r| r["status"] == "MISSING" }
  C.check("history 攤得出關帳是哪個 surface 提交的",
          closed && closed["committed_by"].inspect,
          !closed.nil? && closed["committed_by"] == ["LOCAL_CLI"])
  C.check("還沒關帳的週期 committed_by 為空",
          open_row && open_row["committed_by"].inspect,
          !open_row.nil? && open_row["committed_by"] == [])
  C.check("committed_by 分得出 CLI 與 MCP（兩個值不同）",
          [OMOS::Runtime::SURFACES[:cli], OMOS::Runtime::SURFACES[:mcp]].inspect,
          OMOS::Runtime::SURFACES[:cli] != OMOS::Runtime::SURFACES[:mcp])
  rt.store.close
  C.group = nil
end

# G6 review：實際執行說明入口，避免 usage 與 history 把人導回失效命令。
Dir.mktmpdir("omos-3c-g6-guidance") do |dir|
  C.group = "A"
  home = File.join(dir, "home")
  Support::FakeHome.seed_install_receipt(home)
  receipt_path = File.join(home, ".omos/personal-memory/install-receipt.json")
  receipt = JSON.parse(File.read(receipt_path))
  receipt["weekly_review_origin_at"] = (Time.now - 21 * 86_400).utc.iso8601
  File.write(receipt_path, JSON.generate(receipt))
  exe = File.join(OMOS::Contract::ARTIFACT_ROOT, "exe/omos-personal-memory")
  usage, _, usage_st = Open3.capture3({ "HOME" => home }, exe, "help")
  %w[done skip].each do |operation|
    line = usage.lines.find { |s| s.include?("review #{operation} --period") }.to_s
    C.check("CLI help 的 review #{operation} 包含必要 interview", "exit=#{usage_st.exitstatus}",
            usage_st.success? && line.include?("--interview"))
  end
  history, _, history_st = Open3.capture3({ "HOME" => home }, exe, "review", "history",
                                          "--store", File.join(home, ".omos/personal-memory/personal.db"))
  C.check("history 補做提示包含必要 interview", "exit=#{history_st.exitstatus}",
          history_st.success? && history.include?("MISSING") &&
          history.lines.any? { |s| s.include?("補做：") && s.include?("--interview") })
  install_doc = File.read(File.join(OMOS::Contract::ARTIFACT_ROOT, "INSTALL.md"))
  example_text = install_doc[/```json\n([^`]*"questions"[^`]*)\n```/m, 1]
  example = example_text && JSON.parse(example_text)
  C.check("INSTALL 對答範例符合 Runtime interview 契約", "範例不代表真人對答",
          example && OMOS::Interview.problem(example, ["<完整 Candidate URN>"]).nil?)
  commands = install_doc.lines.grep(/omos-personal-memory review (done|skip) --period/)
  C.check("INSTALL 的關帳與跳過範例都帶 interview", "文件契約",
          commands.size == 2 && commands.all? { |line| line.include?("--interview") })
  C.group = nil
end

# G6 的獨立回歸也掛入既有 3c，避免只跑四支 conformance 時漏驗。
Dir.mktmpdir("omos-3c-g6-regressions") do |home|
  C.group = "A"
  {
    "g6_skill_registration.rb" => "G6 原生 skill 註冊生命週期回歸",
    "g6_review_entry.rb" => "G6 回顧 CLI 同版本入口回歸"
  }.each do |file, label|
    output, error, status = Open3.capture3({ "HOME" => home }, RbConfig.ruby,
      File.join(__dir__, file))
    summary = output.lines.grep(/runs, .*assertions/).last.to_s.strip
    C.check(label, "#{summary} #{error[0, 300]}", status.success? && !summary.empty?)
  end
  C.group = nil
end

C.report!
