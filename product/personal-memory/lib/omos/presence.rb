# frozen_string_literal: true

require "digest"
require "json"
require "open3"
require_relative "installer"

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

    # install receipt 裡的開關鍵。
    RECEIPT_FLAG = "closeout_presence_confirmation"

    module_function

    # **預設關閉。**
    #
    # Owner 裁決 2026-10-02：停止把 Touch ID 當交付或驗收門檻，正常回顧不得
    # 依賴指紋。這條 gate 原本無條件擋住 `commit_closeout`，而 `review done`
    # 就是關帳——等於每週回顧都要按指紋才收得掉。
    #
    # 改成明確 opt-in：install receipt 裡 `closeout_presence_confirmation`
    # 為 true 才啟用。**沒有這個鍵、receipt 不存在、讀不到，都當關閉。**
    #
    # 可回退：要恢復強制只需把預設改成 true，實作與驗收都還在。
    def enabled?(receipt_path = File.expand_path(Installer::RECEIPT_PATH))
      return false unless File.file?(receipt_path)

      JSON.parse(File.read(receipt_path))[RECEIPT_FLAG] == true
    rescue JSON::ParserError, SystemCallError
      false
    end

    # 路徑一律相對於某個 artifact root。
    #
    # `helper_path`／`checksum_path` 用的是本行程所在的 artifact；
    # `*_in(root)` 讓 `doctor` 檢查**它被告知的那個 artifact**——
    # 原本 doctor 的 presence 檢查用全域常數，忽略自己的 `product_root`，
    # 那是設計不一致（也讓 conformance 無法對帶 stub 的 artifact 做檢查）。
    def helper_path_in(root) = File.join(root, HELPER_RELATIVE)
    def checksum_path_in(root) = File.join(root, CHECKSUM_RELATIVE)
    def helper_path = helper_path_in(Contract::ARTIFACT_ROOT)
    def checksum_path = checksum_path_in(Contract::ARTIFACT_ROOT)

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
    def capable?(root: Contract::ARTIFACT_ROOT)
      return false unless problem_for(helper: helper_path_in(root),
                                      checksum: checksum_path_in(root)).nil?

      _out, _err, st = Open3.capture3(helper_path_in(root), "--check")
      st.exitstatus == EXIT_CONFIRMED
    end

    # 真的跳提示。回傳確認時間（ISO8601），否則 raise。
    #
    # conformance 下**一律 raise**：比照 `Schedule.launchctl` 的既有形狀
    # （機器強制，不靠人遵守）。測試要用明確注入的 double，
    # 不得靠環境變數繞過，也不得讓測試在開發機上跳出 Touch ID。
    def confirm!(reason:, now: Time.now.utc)
      guard_helper!(helper_problem)
      guard_identity!(identify, conformance: !ENV["OMOS_CONFORMANCE"].nil?)
      _out, err, st = Open3.capture3(helper_path, "--confirm", reason)
      outcome!(st.exitstatus, err, now: now)
    end

    # helper 自稱是什麼。正式包回 `PRODUCTION`，測試 stub 回 `TEST_STUB`。
    def identify(root: Contract::ARTIFACT_ROOT)
      out, _err, st = Open3.capture3(helper_path_in(root), "--identify")
      st.exitstatus == EXIT_CONFIRMED ? out.strip : nil
    rescue SystemCallError
      nil
    end

    # identity **無條件驗，兩個方向都擋**。
    #
    # 第一版只在 `OMOS_CONFORMANCE` 存在時檢查，於是只證明了一半：
    #
    #   conformance 不會誤用正式 helper   ← 成立
    #   production 不會誤用測試 stub      ← **不成立**
    #
    # review 當場重現：unset `OMOS_CONFORMANCE`、helper 自稱 `TEST_STUB`、
    # checksum 合法 → `confirm!` 直接回時間、exit 0。那等於把 gate 關掉。
    #
    # 現在兩邊都要對：conformance 只收 `TEST_STUB`，其餘情況只收
    # `PRODUCTION`，其他值或 `--identify` 失敗一律拒絕。
    def guard_identity!(identity, conformance:)
      expected = conformance ? IDENTITY_TEST_STUB : IDENTITY_PRODUCTION
      return if identity == expected

      raise Runtime::Rejected.new(
        "PMR_PRESENCE_HELPER_UNAVAILABLE",
        "#{conformance ? "conformance" : "production"} 下 helper 必須自稱 " \
        "#{expected}，實際自稱 #{identity.inspect}"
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
