# frozen_string_literal: true

module Quotes::Draft
  def self.attach(status, target)
    quote = Quote.new(status: status, quoted_status: target, account: status.account, quoted_account: target.account)
    status.assign_pending_quote(quote)
    quote
  end

  def self.check_direct_mention!(status, target, visibility)
    return unless target && visibility.to_s == 'direct'
    return if target.account_id == status.account_id || status.mentions.any? { |mention| mention.account_id == target.account_id && !mention.silent? }

    status.errors.add(:base, I18n.t('statuses.errors.quoted_user_not_mentioned'))
    raise Mastodon::Persistence::RecordInvalid, status
  end
end
