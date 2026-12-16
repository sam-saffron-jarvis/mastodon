# frozen_string_literal: true

module AccountLifecycle::Availability
  extend Redisable

  def self.request_deletion!(account, date: Time.now.utc)
    account.transaction do
      account.ensure_deletion_request!
      account.update!(requested_deletion_at: date)
    end
    disconnect_local_streams(account)
  end

  def self.suspend!(account, date: Time.now.utc, origin: :local, block_email: true)
    account.transaction do
      account.ensure_deletion_request!
      account.update!(suspended_at: date, suspension_origin: origin)
      block_canonical_email(account) if block_email
    end
    disconnect_local_streams(account)
  end

  def self.restore!(account)
    account.transaction do
      account.deletion_request&.destroy!
      account.update!(suspended_at: nil, suspension_origin: nil)
      CanonicalEmailBlock.unblock_account(account.id) if account.local?
    end
  end

  def self.disconnect_local_streams(account)
    redis.publish("timeline:system:#{account.id}", { event: :kill }.to_json) if account.local?
  end
  private_class_method :disconnect_local_streams

  def self.block_canonical_email(account)
    return unless account.local? && account.user_email.present?

    CanonicalEmailBlock.create(reference_account: account, email: account.user_email)
  rescue Mastodon::Persistence::RecordNotUnique
    # Already blocked.
  end
  private_class_method :block_canonical_email
end
