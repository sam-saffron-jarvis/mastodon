# frozen_string_literal: true

class PostStatusService::ImmediateCreation
  class << self
    def call(account, attributes, allowed_mentions:, quoted_status:, visibility:, **)
      status = Status.new(attributes, account: account)
      status.rate_limit = attributes[:rate_limit] if attributes.key?(:rate_limit)

      ProcessMentionsService.new.call(status)
      check_mentions!(status, allowed_mentions)
      check_private_mention_quote!(status, quoted_status, visibility)
      ProcessLinksService.new.call(status)
      attach_quote!(status, quoted_status)
      Antispam.new(status).local_preflight_check!

      status.save!
      after_create_effects(status, quoted_status)
      status
    end

    def check_private_mention_quote!(status, quoted_status, visibility)
      return if quoted_status.nil? || visibility.to_sym != :direct

      return if quoted_status.account_id == status.account_id || status.mentions.any? { |mention| mention.account_id == quoted_status.account_id && !mention.silent }

      status.errors.add(:base, I18n.t('statuses.errors.quoted_user_not_mentioned'))
      raise Mastodon::Persistence::RecordInvalid, status
    end

    private

    def after_create_effects(status, quoted_status)
      quote = status.quote
      return unless quote && quoted_status

      quote.ensure_quoted_access if quote.pending?
    end

    def check_mentions!(status, allowed_mentions)
      return if allowed_mentions.nil?

      expected_account_ids = allowed_mentions.map(&:to_i)
      unexpected_accounts = status.mentions.map(&:account).compact.reject { |mentioned_account| expected_account_ids.include?(mentioned_account.id) }
      return if unexpected_accounts.empty?

      raise PostStatusService::UnexpectedMentionsError.new('Post would be sent to unexpected accounts', unexpected_accounts)
    end

    def attach_quote!(status, quoted_status)
      return if quoted_status.nil?

      quote = Quote.new(status: status, quoted_status: quoted_status, account: status.account, quoted_account: quoted_status.account, legacy: false)
      accepted = quoted_status.local? && StatusPolicy.new(status.account, quoted_status).quote?
      quote.state = accepted ? :accepted : :pending
      status.assign_pending_quote(quote)
    end
  end
end
