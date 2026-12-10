# frozen_string_literal: true

class PostStatusService::ImmediateCreation
  class << self
    # Interim AR adapter. Keep the association builder: it applies attributes
    # in order and installs the account inverse before preflight observes it.
    # The caller owns idempotency and dispatch, not this transaction.
    def call(account, attributes, allowed_mentions:, quoted_status:, visibility:, native_plain_commit: false, native_quote_status_insert: false)
      status = account.statuses.new(attributes)
      status.plain_commit_with_qsql = native_plain_commit
      # An empty scan on a fresh plain draft has no prior rows to reconcile.
      omit_empty_scan = native_plain_commit || (native_quote_status_insert && empty_quote_draft?(status))
      scan_plain = omit_empty_scan && status.text.is_a?(String)
      ProcessMentionsService.new.call(status) unless scan_plain && !Account::MENTION_RE.match?(status.text)
      check_mentions!(status, allowed_mentions)
      check_private_mention_quote!(status, quoted_status, visibility)
      ProcessLinksService.new.call(status) unless scan_plain && Extractor.extract_urls_with_indices(status.text).empty?
      attach_quote!(status, quoted_status, native_status_insert: native_quote_status_insert)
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

    def empty_quote_draft?(status)
      status.instance_of?(Status) && status.local? && status.new_record? && status.id.nil? && !status.strict_loading? &&
        %i(mentions tagged_objects).none? { |name| status.association_cached?(name) }
    end

    def check_mentions!(status, allowed_mentions)
      return if allowed_mentions.nil?

      expected_account_ids = allowed_mentions.map(&:to_i)
      unexpected_accounts = status.mentions.map(&:account).to_a.reject { |mentioned_account| expected_account_ids.include?(mentioned_account.id) }
      return if unexpected_accounts.empty?

      raise PostStatusService::UnexpectedMentionsError.new('Post would be sent to unexpected accounts', unexpected_accounts)
    end

    def attach_quote!(status, quoted_status, native_status_insert:)
      return if quoted_status.nil?

      status.quote = create_pending_quote(status, quoted_status, native_status_insert)
      if native_status_insert
        status.quote.ensure_quoted_access(native_sql: true)
      else
        status.quote.ensure_quoted_access
      end
      if quoted_status.local? && StatusPolicy.new(status.account, quoted_status).quote?
        native_status_insert ? status.quote.accept!(native_sql: true) : status.quote.accept!
      end
    end

    def create_pending_quote(status, quoted_status, native_status_insert)
      # Select the typed leaves only inside Quote.create's own transaction.
      # Never carry the hint into the later save or retry a failed write.
      status.native_quote_status_insert = true if native_status_insert
      Quote.create(quoted_status: quoted_status, status: status)
    ensure
      status.native_quote_status_insert = false if native_status_insert
    end
  end
end
