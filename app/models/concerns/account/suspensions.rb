# frozen_string_literal: true

module Account::Suspensions
  def suspended? = suspended_at.present? && !instance_actor?
  def suspended_locally? = suspended? && suspension_origin_local?
  def suspended_permanently? = suspended? && deletion_request.nil?
  def suspended_temporarily? = suspended? && deletion_request.present?
  def unavailable? = deleted? || suspended?
  def permanently_unavailable? = unavailable? && deletion_request.nil?

  def suspend!(date: Time.now.utc, origin: :local, block_email: true)
    transaction do
      create_deletion_request!
      update!(suspended_at: date, suspension_origin: origin)
      create_canonical_email_block! if block_email
    end
    redis.publish("timeline:system:#{id}", { event: :kill }.to_json) if local?
  end

  def unsuspend!
    transaction do
      deletion_request&.destroy!
      update!(suspended_at: nil, suspension_origin: nil)
      destroy_canonical_email_block!
    end
  end

  def create_canonical_email_block!
    return unless local? && user_email.present?

    begin
      CanonicalEmailBlock.create(reference_account: self, email: user_email)
    rescue Mastodon::Persistence::RecordNotUnique
      # already blocked
    end
  end

  def destroy_canonical_email_block!
    return unless local?

    CanonicalEmailBlock.unblock_account(id)
  end
end
