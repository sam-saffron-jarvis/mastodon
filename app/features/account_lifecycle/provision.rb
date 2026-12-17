# frozen_string_literal: true

# Local actor defaults applied after caller-supplied keys are persisted.
module AccountLifecycle::Provision
  def self.after_insert(account, reach_filter_staged:)
    create_signing_key_if_missing(account)
    return unless account.local? && !account.instance_actor? && !reach_filter_staged

    provision_reach_filter(account.id)
  rescue StandardError => e
    Rails.logger.warn("account create dependencies failed: #{e.class}: #{e.message}")
  end

  # The instance actor can predate the keypairs table. Repair it when used
  # without replacing a legacy key or creating another key for a keyed actor.
  def self.ensure_signing_key!(account)
    return unless needs_signing_key?(account)

    create_signing_key_if_missing(account)
    account.save!
  end

  def self.needs_signing_key?(account)
    account.local? && account.public_key.blank? && !account.keypairs_present?
  end
  private_class_method :needs_signing_key?

  def self.create_signing_key_if_missing(account)
    return unless needs_signing_key?(account)

    keypair = OpenSSL::PKey::RSA.new(2048)
    Keypair.create!(
      account_id: account.id,
      local_fragment: "#rsa-#{SecureRandom.hex(8)}",
      type: :rsa,
      public_key: keypair.public_key.to_pem,
      private_key: keypair.to_pem
    )
  end
  private_class_method :create_signing_key_if_missing

  def self.provision_reach_filter(account_id)
    AccountReachFilter.provision_for_signed_fetch!(account_id)
  rescue Mastodon::Persistence::RecordNotUnique, Mastodon::Persistence::RecordInvalid
    nil
  end
  private_class_method :provision_reach_filter
end
