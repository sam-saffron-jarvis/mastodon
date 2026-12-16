# frozen_string_literal: true

module AccountLifecycle::Availability
  extend Redisable

  def self.request_deletion!(account, date: Time.now.utc)
    mark_unavailable!(account, requested_deletion_at: date)
  end

  def self.suspend!(account, date: Time.now.utc, origin: :local, block_email: true)
    mark_unavailable!(account, suspended_at: date, suspension_origin: origin) do
      block_canonical_email(account) if block_email
    end
  end

  def self.restore!(account)
    with_current_availability(account) do
      AccountDeletionRequest.delete_for_account(account.id)
      account.update!(suspended_at: nil, suspension_origin: nil)
      CanonicalEmailBlock.unblock_account(account.id) if account.local?
    end
  end

  def self.mark_unavailable!(account, **fields)
    with_current_availability(account) do
      AccountDeletionRequest.create!(account_id: account.id) unless account.deletion_request
      account.update!(fields)
      yield if block_given?
    end
    redis.publish("timeline:system:#{account.id}", { event: :kill }.to_json) if account.local?
  end
  private_class_method :mark_unavailable!

  def self.with_current_availability(account)
    Account.transaction do |db|
      # This existing grant locks the account row (no key change), not a pin.
      # Serialize before reading or changing its deletion request.
      raise Mastodon::Persistence::RecordNotFound unless StatusPins::Queries::LockPinOwner.call(db, id: account.id)

      account.refresh_availability(AccountLifecycle::Queries::AvailabilityState.call(db, id: account.id))
      yield
    end
  end
  private_class_method :with_current_availability

  def self.block_canonical_email(account)
    return unless account.local? && (email = account.user_email).present?

    # A concurrent block of this hash must roll back only the insert attempt.
    Account.transaction(requires_new: true) do
      CanonicalEmailBlock.create(reference_account: account, email:)
    end
  rescue Mastodon::Persistence::RecordNotUnique
    # Already blocked.
  end
  private_class_method :block_canonical_email
end
