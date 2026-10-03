# frozen_string_literal: true

# 只在 mktemp HOME 操作；不啟動 Host 或排程。
require "tmpdir"
require "fileutils"
require "digest"
require "open3"
require "rbconfig"
require "minitest/autorun"
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "omos/installer"
ENV["OMOS_CONFORMANCE"] = "1"

class G6SkillRegistrationTest < Minitest::Test
  def setup
    @tmp = Dir.mktmpdir("omos-g6-skill-")
    @home = File.join(@tmp, "home")
    @source = File.join(@tmp, "source")
    FileUtils.mkdir_p([@home, @source])
    OMOS::Installer::PAYLOAD_ENTRIES.each do |entry|
      path = File.expand_path("../#{entry}", __dir__)
      FileUtils.cp_r(path, File.join(@source, entry)) if File.exist?(path)
    end
    @old_home = ENV["HOME"]
    ENV["HOME"] = @home
    @installer = OMOS::Installer.new(home: @home, product_root: @source)
    @alias = File.join(@home, ".claude/skills/omos-weekly-review")
    @target = File.join(@home, ".omos/personal-memory/current/skills/weekly-review")
  end

  def teardown
    ENV["HOME"] = @old_home
    FileUtils.remove_entry(@tmp) if @tmp && Dir.exist?(@tmp)
  end

  def seed_owned
    FileUtils.mkdir_p(File.dirname(@alias))
    File.symlink(@target, @alias)
  end

  def assert_owned
    assert File.symlink?(@alias), "原生 skill 必須是 symlink"
    assert_equal @target, File.readlink(@alias)
  end

  def assert_readable
    assert_owned
    assert_equal File.binread(File.join(@source, "skills/weekly-review/SKILL.md")),
                 File.binread(File.join(@alias, "SKILL.md"))
  end

  # 不跟隨 symlink，才能抓到 foreign、dangling 及目錄殘件。
  def tree(root = @home)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: root).sort.to_h do |rel|
      path = File.join(root, rel)
      stat = File.lstat(path)
      value = if stat.symlink?
                [:link, File.readlink(path)]
              elsif stat.directory?
                [:directory, stat.mode]
              else
                [:file, stat.mode, Digest::SHA256.file(path).hexdigest]
              end
      [rel, value]
    end
  end

  def inject(method, after: false)
    @installer.define_singleton_method(method) do |*args, **kwargs|
      super(*args, **kwargs) if after
      raise IOError, "注入 #{method}"
    end
  end

  def with_fault(receiver, method, replacement)
    original = receiver.method(method)
    receiver.define_singleton_method(method) { |*args, **kwargs| replacement.call(*args, **kwargs) }
    yield
  ensure
    receiver.define_singleton_method(method, original)
  end

  def test_first_install_and_idempotence
    first = @installer.install
    assert_readable
    inode = File.lstat(@alias).ino
    assert_equal first[:artifact_id], @installer.install[:artifact_id]
    assert_equal inode, File.lstat(@alias).ino
    refute File.exist?(File.join(@home, ".codex/skills"))
  end

  def test_first_install_can_create_missing_home_with_external_store
    Dir.rmdir(@home)
    @installer = OMOS::Installer.new(home: @home, product_root: @source,
                                     store_path: File.join(@tmp, "external.db"))
    result = begin
      @installer.install
    rescue SystemCallError => error
      error
    end
    assert_kind_of Hash, result
    assert_readable
    assert File.file?(@installer.store_path)
  end

  def test_only_requested_host_registers_skill
    File.unlink(File.join(@source, "skills/weekly-review/SKILL.md"))
    @installer.install(hosts: ["Codex"])
    refute File.symlink?(@alias)
    refute File.exist?(File.join(@home, ".claude"))
  end

  def test_missing_source_skill_rejects_first_install_without_side_effects
    File.unlink(File.join(@source, "skills/weekly-review/SKILL.md"))
    before = tree
    assert_raises(OMOS::Installer::Failed) { @installer.install }
    assert_equal before, tree
  end

  def test_missing_source_skill_rejects_upgrade_and_preserves_installation
    @installer.install
    assert_readable
    before = tree
    File.unlink(File.join(@source, "skills/weekly-review/SKILL.md"))
    assert_raises(OMOS::Installer::Failed) { @installer.upgrade }
    assert_equal before, tree
  end

  def test_existing_exact_dangling_alias_is_owned_and_preserved
    seed_owned
    inode = File.lstat(@alias).ino
    @installer.install
    assert_readable
    assert_equal inode, File.lstat(@alias).ino
  end

  def test_upgrade_and_rollback_follow_current_without_rewriting_alias
    first = @installer.install[:artifact_id]
    assert_readable
    original = File.binread(File.join(@alias, "SKILL.md"))
    inode = File.lstat(@alias).ino
    File.open(File.join(@source, "skills/weekly-review/SKILL.md"), "a") { |f| f.puts "\n測試新版" }
    second = @installer.upgrade[:artifact_id]
    refute_equal first, second
    assert_readable
    before = tree
    assert_raises(OMOS::Installer::Failed) { @installer.rollback(fail_before_receipt: true) }
    assert_equal before, tree
    @installer.rollback
    assert_equal original, File.binread(File.join(@alias, "SKILL.md"))
    assert_equal inode, File.lstat(@alias).ino
    assert_equal first, @installer.receipt["artifact_id"]
  end

  %i[file directory foreign_link dangling_link relative_link].each do |kind|
    define_method("test_#{kind}_conflict_is_rejected_before_any_install_side_effect") do
      FileUtils.mkdir_p(File.dirname(@alias))
      case kind
      when :file then File.write(@alias, "外來檔案")
      when :directory then Dir.mkdir(@alias)
      when :foreign_link then File.symlink(@source, @alias)
      when :dangling_link then File.symlink(File.join(@tmp, "missing"), @alias)
      when :relative_link then File.symlink("../../.omos/personal-memory/current/skills/weekly-review", @alias)
      end
      before = tree
      assert_raises(OMOS::Installer::Failed) { @installer.install }
      assert_equal before, tree
    end
  end

  %w[.claude .claude/skills].each do |relative|
    define_method("test_parent_file_conflict_#{relative.tr('/', '_')}") do
      path = File.join(@home, relative)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "外來檔案")
      before = tree
      assert_raises(OMOS::Installer::Failed) { @installer.install }
      assert_equal before, tree
    end
  end

  %i[materialize_artifact write_launchers activate write_receipt].each do |stage|
    define_method("test_install_failure_at_#{stage}_removes_only_new_alias_and_directories") do
      inject(stage, after: %i[write_launchers activate].include?(stage))
      assert_raises(IOError) { @installer.install }
      refute File.symlink?(@alias)
      refute File.exist?(File.join(@home, ".claude")), "此次 mkdir 必須撤回"
      refute File.exist?(@installer.store_path)
      refute File.exist?(@installer.receipt_path)
      refute File.symlink?(@installer.current_link)
    end
  end

  def test_host_write_failure_removes_new_alias_but_keeps_preexisting_parent
    Dir.mkdir(File.join(@home, ".claude"))
    assert_raises(OMOS::Installer::Failed) { @installer.install(fail_after: "Claude Code") }
    refute File.symlink?(@alias)
    assert_equal [], Dir.children(File.join(@home, ".claude"))
  end

  def test_failed_upgrade_preserves_existing_owned_alias_and_activation
    @installer.install
    assert_readable
    before = tree
    inode = File.lstat(@alias).ino
    File.open(File.join(@source, "skills/weekly-review/SKILL.md"), "a") { |f| f.puts "新版" }
    assert_raises(OMOS::Installer::Failed) { @installer.install(fail_after: "Claude Code") }
    assert_equal before, tree
    assert_equal inode, File.lstat(@alias).ino
  end

  def test_failed_first_install_preserves_preexisting_owned_dangling_alias
    seed_owned
    inode = File.lstat(@alias).ino
    assert_raises(OMOS::Installer::Failed) { @installer.install(fail_after: "Claude Code") }
    assert_owned
    assert_equal inode, File.lstat(@alias).ino
  end

  def test_mkdir_failure_rolls_back_only_created_parent
    original = Dir.method(:mkdir)
    failing = lambda do |path, *args|
      raise IOError, "注入 mkdir" if path == File.dirname(@alias)
      original.call(path, *args)
    end
    with_fault(Dir, :mkdir, failing) do
      assert_raises(IOError) { @installer.install }
    end
    refute File.exist?(File.join(@home, ".claude"))
    refute File.exist?(@installer.store_path)
  end

  def test_symlink_failure_rolls_back_created_directories
    original = File.method(:symlink)
    failing = lambda do |target, path|
      raise IOError, "注入 symlink" if path == @alias
      original.call(target, path)
    end
    with_fault(File, :symlink, failing) { assert_raises(IOError) { @installer.install } }
    refute File.exist?(File.join(@home, ".claude"))
    refute File.exist?(@installer.store_path)
  end

  def test_uninstall_removes_owned_alias_and_preserves_store
    @installer.install
    assert_readable
    @installer.uninstall
    refute File.symlink?(@alias)
    assert File.file?(@installer.store_path)
    refute File.symlink?(@installer.current_link)
  end

  %i[file directory dangling_link].each do |kind|
    define_method("test_uninstall_preserves_foreign_#{kind}") do
      @installer.install
      File.unlink(@alias) if File.symlink?(@alias)
      FileUtils.mkdir_p(File.dirname(@alias))
      case kind
      when :file then File.write(@alias, "覆寫")
      when :directory then Dir.mkdir(@alias)
      when :dangling_link then File.symlink(File.join(@tmp, "foreign"), @alias)
      end
      before = tree(File.dirname(@alias))
      @installer.uninstall
      assert_equal before, tree(File.dirname(@alias))
    end
  end

  def test_uninstall_failure_restores_symlink_and_host_files
    @installer.install
    assert_readable
    before = tree
    inject(:remove_activation)
    assert_raises(IOError) { @installer.uninstall }
    assert_equal before, tree
    assert_readable
  end

  def test_uninstall_removes_owned_alias_from_an_older_install
    @installer.install
    seed_owned unless File.symlink?(@alias)
    @installer.uninstall
    refute File.symlink?(@alias)
  end

  def test_uninstall_unlink_failure_preserves_entire_installation
    @installer.install
    before = tree
    original = File.method(:unlink)
    failing = lambda do |path, *args|
      raise IOError, "注入 unlink" if path == @alias
      original.call(path, *args)
    end
    with_fault(File, :unlink, failing) { assert_raises(IOError) { @installer.uninstall } }
    assert_equal before, tree
    assert_readable
  end

  def test_uninstall_failure_preserves_foreign_override_created_during_transaction
    @installer.install
    link = @alias
    @installer.define_singleton_method(:remove_activation) do
      File.write(link, "交易期間的外來覆寫")
      raise IOError, "注入卸載失敗"
    end
    assert_raises(IOError) { @installer.uninstall }
    refute File.symlink?(@alias)
    assert_equal "交易期間的外來覆寫", File.read(@alias)
  end

  def test_installed_skill_is_readable_with_source_checkout_unavailable
    @installer.install
    assert_readable
    expected = File.binread(File.join(@alias, "SKILL.md"))
    File.rename(@source, "#{@source}-unavailable")
    output, status = Open3.capture2(RbConfig.ruby, "-e", "STDOUT.binmode; STDOUT.write(File.binread(ARGV.fetch(0)))",
                                   File.join(@alias, "SKILL.md"), chdir: @home)
    assert status.success?
    assert_equal expected, output.b
    assert File.realpath(@alias).start_with?("#{File.realpath(@installer.versions_dir)}/")
  end
end
