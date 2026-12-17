# frozen_string_literal: true

module Posting::Create
  class << self
    def call(account, attributes, rate_limit: false, allowed_mentions:, quoted_status:, visibility:)
      status = Status.new(attributes, account: account)

      # Fresh drafts have no existing mentions or links to remove. Rich text
      # still runs both scanners before the direct-quote mention safeguard.
      scan = !quoted_status || scan_quote_text?(status.text)
      ProcessMentionsService.new.call(status) if scan
      validate_mentions!(status, allowed_mentions: allowed_mentions, quoted_status: quoted_status, visibility: visibility)
      ProcessLinksService.new.call(status) if scan

      if quoted_status
        quote = with_claimable_media(status) { Quotes::Creation.save_pending!(status, quoted_status, rate_limit:) }
        Quotes::Creation.finish!(status, quote)
      else
        Antispam.new(status).local_preflight_check!
        with_claimable_media(status) { Posting::Insert.call(status, rate_limit:) }
      end
      status
    end

    def validate_mentions!(status, allowed_mentions:, quoted_status:, visibility:)
      check_mentions!(status, allowed_mentions)
      Quotes::Draft.check_direct_mention!(status, quoted_status, visibility)
    end

    private

    def scan_quote_text?(text)
      !text.is_a?(String) || !text.valid_encoding? || text.match?(%r{[#＃@:/]}) ||
        Extractor.extract_urls_with_indices(text).any?
    end

    def with_claimable_media(status)
      attachments = status.media_attachments
      Posting::Media.with_claimed(status.account, attachments) do |locked|
        status.preload_media_attachments(locked) unless locked.equal?(attachments)
        yield
      end
    end

    def check_mentions!(status, allowed_mentions)
      return if allowed_mentions.nil?

      expected_account_ids = allowed_mentions.map(&:to_i)
      unexpected_accounts = status.mentions.map(&:account).compact.reject { |mentioned_account| expected_account_ids.include?(mentioned_account.id) }
      return if unexpected_accounts.empty?

      raise PostStatusService::UnexpectedMentionsError.new('Post would be sent to unexpected accounts', unexpected_accounts)
    end
  end
end
