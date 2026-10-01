# frozen_string_literal: true

require_relative "evidence_snapshot"

module OMOS
  # capture 的來源，**檔案與文字共用同一個形狀**。
  #
  # 為什麼要這個東西：`EvidenceSnapshot.capture` 原本從 `source_path` 推導三件
  # 事——副檔名是否受支援、`source_anchor_profile`、`original_filename`。
  # MCP 的 capture 收到的是**文字**，沒有路徑可以推導。
  #
  # 兩條路**不得各自組裝**（切分文件 §4.6：不得出現第二套 EvidenceSnapshot
  # 或 Candidate 組裝）。所以把「來源」抽成值物件，capture 只認這一種輸入。
  CaptureSource = Struct.new(:bytes, :profile, :origin, keyword_init: true) do
    # `origin` 是 envelope 要記的來源識別。檔案記檔名，MCP 記 provenance。
    def to_origin = origin.dup.freeze
  end

  module CaptureSource::Build
    module_function

    # 副檔名 → profile。**單一來源**：原本這個對應寫在 capture 裡，
    # 文字來源沒有副檔名可以推，所以抽出來讓兩邊共用同一張表。
    PROFILE_BY_EXT = { ".md" => "MARKDOWN_TEXT_V1", ".txt" => "PLAIN_TEXT_V1" }.freeze
    PROFILES = PROFILE_BY_EXT.values.freeze

    # CLI 路徑：與修正前完全相同的檢查順序與錯誤碼。
    def from_path(source_path)
      ext = File.extname(source_path).downcase
      profile = PROFILE_BY_EXT[ext]
      if profile.nil?
        raise EvidenceSnapshot::Rejected.new(
          "INBOX_UNSUPPORTED_FORMAT",
          "#{ext.empty? ? "（無副檔名）" : ext}；v1 只收 #{PROFILE_BY_EXT.keys.join("／")}"
        )
      end
      unless File.file?(source_path) && File.readable?(source_path)
        raise EvidenceSnapshot::Rejected.new("INBOX_SOURCE_UNREADABLE", source_path)
      end

      bytes = File.binread(source_path)
      CaptureSource.new(bytes: bytes, profile: profile,
                        origin: { "kind" => "FILE",
                                  "original_filename" => File.basename(source_path),
                                  "original_path" => File.expand_path(source_path) })
    end

    # MCP 路徑：收文字。
    #
    # `profile` **必須明確給**，不猜——猜錯會讓 Markdown 被當純文字存，
    # 而 profile 是寫進 envelope 的來源識別，事後無法分辨。
    #
    # `provenance` 必須帶 host 與 session，而且**由 server 從 binding 取得，
    # 不得是模型可填的 tool 參數**。這裡只驗它齊備；來源正確性由呼叫端的
    # binding 負責（那是 Host 注入的）。
    def from_text(text, profile:, provenance:)
      unless PROFILES.include?(profile)
        raise EvidenceSnapshot::Rejected.new(
          "INBOX_UNSUPPORTED_FORMAT", "#{profile.inspect}；v1 只收 #{PROFILES.join("／")}"
        )
      end
      unless text.is_a?(String)
        raise EvidenceSnapshot::Rejected.new("INBOX_SOURCE_UNREADABLE", text.class.to_s)
      end

      missing = %w[executor_ref executor_session_ref].reject do |k|
        provenance.is_a?(Hash) && provenance[k].is_a?(String) && !provenance[k].strip.empty?
      end
      unless missing.empty?
        raise EvidenceSnapshot::Rejected.new("INBOX_CAPTURE_PROVENANCE_INCOMPLETE",
                                             "缺 #{missing.join("／")}")
      end

      CaptureSource.new(
        bytes: text.dup.force_encoding(Encoding::BINARY), profile: profile,
        origin: { "kind" => "MCP_TEXT",
                  "executor_ref" => provenance["executor_ref"],
                  "executor_session_ref" => provenance["executor_session_ref"] }
      )
    end
  end
end
