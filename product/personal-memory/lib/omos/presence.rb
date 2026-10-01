# frozen_string_literal: true

require "digest"
require "open3"

module OMOS
  # 關帳在場確認。
  #
  # **定位（卡 §1，Owner 明訂）**：讓關帳**無法靜默完成**。
  # 它**不證明**「這個人看過並同意了這一筆」——`localizedReason` 是呼叫端給的，
  # 呼叫端可以顯示一段看起來正常的理由而實際在做別的事（confused deputy）。
  #
  # 所以這裡產生的證據欄位叫 `user_presence_at`，**不是** `informed_consent`
  # 也不是 `accepted_by_human`，而且**不得**寫進 `personal_acceptance_ref`。
  #
  # 明確不在宣稱範圍：**直接竄改 Store**。有人直接改 SQLite 檔案，這條擋不住。
  module Presence
    HELPER_RELATIVE = "vendor/presence/omos-presence-confirm"
    CHECKSUM_RELATIVE = "vendor/presence/omos-presence-confirm.sha256"

    # 退出碼是 helper 的對外契約（見 helper/presence/presence_confirm.swift）。
    IDENTITY_PRODUCTION = "PRODUCTION"
    IDENTITY_TEST_STUB = "TEST_STUB"

    EXIT_CONFIRMED = 0
    EXIT_NOT_CONFIRMED = 10
    EXIT_CAPABILITY_UNAVAILABLE = 11

    module_function

    def helper_path = File.join(Contract::ARTIFACT_ROOT, HELPER_RELATIVE)
    def checksum_path = File.join(Contract::ARTIFACT_ROOT, CHECKSUM_RELATIVE)

    # helper 的完整性。**缺失、損壞、不可執行一律拒絕**（Owner 明訂，
    # 不加降級繞過）——否則只要把檔案刪掉這條 gate 就等於不存在。
    def helper_problem = problem_for(helper: helper_path, checksum: checksum_path)

    # 純函式，吃路徑。抽出來的理由：要測得到「缺失／不可執行／checksum 不符」
    # 這三種情況，而真實路徑來自 `Contract::ARTIFACT_ROOT`。
    # **不提供覆寫真實路徑的 seam** ——那會變成繞過 gate 的後門。
    def problem_for(helper:, checksum:)
      return "helper 不存在：#{HELPER_RELATIVE}" unless File.file?(helper)
      return "helper 不可執行：#{HELPER_RELATIVE}" unless File.executable?(helper)
      return "checksum 檔不存在：#{CHECKSUM_RELATIVE}" unless File.file?(checksum)

      expected = File.read(checksum).strip
      actual = Digest::SHA256.file(helper).hexdigest
      return "helper checksum 不符（預期 #{expected[0, 12]}…，實際 #{actual[0, 12]}…）" unless expected == actual

      nil
    end

    # 能力查詢，**不會跳提示**。給 doctor 與安裝前相容性檢查用。
    def capable?
      return false unless helper_problem.nil?

      _out, _err, st = Open3.capture3(helper_path, "--check")
      st.exitstatus == EXIT_CONFIRMED
    end

    # 真的跳提示。回傳確認時間（ISO8601），否則 raise。
    #
    # conformance 下**一律 raise**：比照 `Schedule.launchctl` 的既有形狀
    # （機器強制，不靠人遵守）。測試要用明確注入的 double，
    # 不得靠環境變數繞過，也不得讓測試在開發機上跳出 Touch ID。
    def confirm!(reason:, now: Time.now.utc)
      guard_helper!(helper_problem)
      guard_conformance_identity!(identify) if ENV["OMOS_CONFORMANCE"]
      _out, err, st = Open3.capture3(helper_path, "--confirm", reason)
      outcome!(st.exitstatus, err, now: now)
    end

    # helper 自稱是什麼。正式包回 `PRODUCTION`，測試 stub 回 `TEST_STUB`。
    def identify
      out, _err, st = Open3.capture3(helper_path, "--identify")
      st.exitstatus == EXIT_CONFIRMED ? out.strip : nil
    end

    # conformance 下**要求 helper 是測試 stub**。
    #
    # 這不是降級繞過，方向是反的：忘了在測試 artifact 裡放 stub 時會**當場
    # 拒絕**，而不是安靜地在開發機上跳出 Touch ID 提示。正式包的 helper 自稱
    # `PRODUCTION`，所以拿正式包跑 conformance 一定被擋。
    #
    # 交付側的斷言是反向的：正式包的 helper 必須自稱 `PRODUCTION`
    # 且是 universal Mach-O，不得是腳本。
    def guard_conformance_identity!(identity)
      return if identity == IDENTITY_TEST_STUB

      raise Runtime::Rejected.new(
        "PMR_PRESENCE_HELPER_UNAVAILABLE",
        "conformance 下 helper 必須是協定相容的測試 stub（自稱 " \
        "#{IDENTITY_TEST_STUB}），實際自稱 #{identity.inspect}"
      )
    end

    # 以下兩支是**純判定**，抽出來的理由是可觀測性。
    #
    # 原本它們寫在 `confirm!` 裡，而 `confirm!` 在 conformance 下第一行就
    # raise，所以「helper 缺失時放行」與「未知退出碼當成成功」這兩種變異
    # **走不到、不會轉紅**（本輪變異 R4／R5 當場證實是假綠）。
    def guard_helper!(problem)
      return if problem.nil?

      raise Runtime::Rejected.new("PMR_PRESENCE_HELPER_UNAVAILABLE", problem)
    end

    def outcome!(status, err, now: Time.now.utc)
      message = err.to_s.strip
      case status
      when EXIT_CONFIRMED then now.utc.iso8601
      when EXIT_NOT_CONFIRMED
        raise Runtime::Rejected.new("PMR_PRESENCE_NOT_CONFIRMED", message[0, 120])
      when EXIT_CAPABILITY_UNAVAILABLE
        raise Runtime::Rejected.new("PMR_PRESENCE_CAPABILITY_UNAVAILABLE", message[0, 120])
      else
        # 執行失敗也拒絕。**未知的退出碼不得當成成功** ——
        # helper 被換成別的程式、或 crash 回 139，都不是「確認過了」。
        raise Runtime::Rejected.new("PMR_PRESENCE_HELPER_UNAVAILABLE",
                                    "未預期的退出碼 #{status.inspect}：#{message[0, 90]}")
      end
    end
  end
end
