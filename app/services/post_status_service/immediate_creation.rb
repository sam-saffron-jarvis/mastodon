# frozen_string_literal: true

class PostStatusService::ImmediateCreation
  class << self
    # Interim AR adapter. Keep the association builder: it applies attributes
    # in order and installs the account inverse before preflight observes it.
    # The caller owns idempotency and dispatch, not this transaction.
    def call(account, attributes, allowed_mentions:, quoted_status:, visibility:, native_plain_commit: false)
      status = account.statuses.new(attributes)
      status.plain_commit_with_qsql = native_plain_commit
      # A new plain status has no previous mentions or links to reconcile.
      scan_plain = native_plain_commit && status.text.is_a?(String)
      ProcessMentionsService.new.call(status) unless scan_plain && !Account::MENTION_RE.match?(status.text)
      check_mentions!(status, allowed_mentions)
      check_private_mention_quote!(status, quoted_status, visibility)
      ProcessLinksService.new.call(status) unless scan_plain && Extractor.extract_urls_with_indices(status.text).empty?
      attach_quote!(status, quoted_status)
      Antispam.new(status).local_preflight_check!

      # Join any caller transaction. The save includes associated media updates
      # and nested children; do not run validation or create a savepoint early.
      ApplicationRecord.transaction { status.save! }
      status
    end

    def check_private_mention_quote!(status, quoted_status, visibility)
      return if quoted_status.nil? || visibility.to_sym != :direct

      # The mentions are not persisted yet.
      return if quoted_status.account_id == status.account_id || status.mentions.to_a.any? { |mention| mention.account_id == quoted_status.account_id && !mention.silent }

      status.errors.add(:base, I18n.t('statuses.errors.quoted_user_not_mentioned'))
      raise ActiveRecord::RecordInvalid, status
    end

    private

    def check_mentions!(status, allowed_mentions)
      return if allowed_mentions.nil?

      expected_account_ids = allowed_mentions.map(&:to_i)
      unexpected_accounts = status.mentions.map(&:account).to_a.reject { |mentioned_account| expected_account_ids.include?(mentioned_account.id) }
      return if unexpected_accounts.empty?

      raise PostStatusService::UnexpectedMentionsError.new('Post would be sent to unexpected accounts', unexpected_accounts)
    end

    def attach_quote!(status, quoted_status)
      return if quoted_status.nil?

      status.quote = Quote.create(quoted_status: quoted_status, status: status)
      status.quote.ensure_quoted_access
      status.quote.accept! if quoted_status.local? && StatusPolicy.new(status.account, quoted_status).quote?
    end
  end
end
