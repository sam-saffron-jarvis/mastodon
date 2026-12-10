# frozen_string_literal: true

class PostStatusService::ImmediateCreation
  AR_VERSION = Gem::Version.new('8.1.4.1')
  private_constant :AR_VERSION

  class << self
    # Interim AR adapter. Keep the association builder: it applies attributes
    # in order and installs the account inverse before preflight observes it.
    # The caller owns idempotency and dispatch, not this transaction.
    def call(account, attributes, allowed_mentions:, quoted_status:, visibility:, native_plain_commit: false, native_quote_status_insert: false)
      status = if native_quote_status_insert && ordinary_quote_build?(account, attributes)
                 build_quote_draft(account, attributes)
               else
                 account.statuses.new(attributes)
               end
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

      # Only the guarded, already committed quote can use the standalone phase.
      # Otherwise join the caller transaction for validation and child saves.
      unless native_quote_status_insert && quoted_status && PostStatusService::StandaloneQuoteFinalSave.try_save(status)
        ApplicationRecord.transaction { status.save! }
      end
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

    def ordinary_quote_build?(account, attributes)
      return false unless ActiveRecord.gem_version == AR_VERSION && ActiveRecord.query_transformers.empty?
      return false unless HomeTimelineDatabase.direct_available? && !Status.connection_pool.active_connection?
      return false unless account.instance_of?(Account) && account.persisted? && !account.strict_loading? && !account.association_cached?(:statuses)
      return false unless account.method(:statuses).owner.equal?(Account.send(:generated_association_methods))
      return false unless attributes[:media_attachments] == [] && attributes[:ordered_media_attachment_ids] == [] && !attributes.key?(:poll_attributes) && !attributes.key?(:deleted_at)
      return false if Status.current_scope || Status.global_current_scope
      return false unless Status.scope_for_association.values == Status.unscoped.recent.kept.values

      reflection = Account.reflect_on_association(:statuses)
      reflection&.macro == :has_many && reflection.klass == Status && !reflection.through_reflection? && !reflection.has_scope? &&
        reflection.foreign_key == 'account_id' && reflection.active_record_primary_key == 'id' && reflection.inverse_of&.name == :account &&
        reflection.options[:as].nil? && !reflection.options[:disable_joins]
    end

    def build_quote_draft(account, attributes)
      association = account.association(:statuses)
      # The checked has-many scope adds only the owner and the kept predicate.
      # Supply those before after_initialize, with the real inverse and the
      # same add callbacks, without compiling an alias-tracked Rails scope.
      draft = Status.new(attributes) do |status|
        status.account_id = account.id
        status.deleted_at = nil
        association.set_inverse_instance(status)
      end
      association.add_to_target(draft, replace: true)
    end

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
      if native_status_insert && (quote = PostStatusService::StandalonePendingQuote.try_create(status, quoted_status))
        return quote
      end

      # Select the typed leaves only inside Quote.create's own transaction.
      # Never carry the hint into the later save or retry a failed write.
      status.native_quote_status_insert = true if native_status_insert
      Quote.create(quoted_status: quoted_status, status: status)
    ensure
      status.native_quote_status_insert = false if native_status_insert
    end
  end
end
