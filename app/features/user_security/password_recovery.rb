# frozen_string_literal: true

module UserSecurity::PasswordRecovery
  # The edit form only checks that the token exists. Expiry and the guarded
  # write are evaluated by reset_by_token, as in Devise's update flow.
  def self.token_present?(model, token)
    return false if token.blank?

    digest = model.token_digest(:reset_password_token, token.to_s)
    return false if digest.blank?

    model.read { |db| UserSecurity::Queries::ResetTokenExists.call(db, token_digest: digest) }.present?
  end

  def self.reset_by_token(model, attributes)
    attributes.try(:permit!) if attributes.respond_to?(:permit!)
    attrs = attributes.respond_to?(:to_h) ? attributes.to_h.symbolize_keys : attributes.symbolize_keys
    token = attrs[:reset_password_token]
    digest = model.token_digest(:reset_password_token, token.to_s)
    user = model.find_or_initialize_with_errors([:reset_password_token], { reset_password_token: digest })

    if user.persisted?
      if user.reset_password_period_valid?
        user.reset_password(attrs[:password], attrs[:password_confirmation], expected_token: digest)
      else
        user.errors.add(:reset_password_token, :expired)
      end
    end
    user.reset_password_token = token if user.reset_password_token.present?
    user
  end

  def self.send_instructions(user)
    return false if user.encrypted_password.blank? && !user.external?

    raw, digest = Devise.token_generator.generate(user.class, :reset_password_token)
    user.reset_password_token = digest
    user.reset_password_sent_at = Time.now.utc
    user.save(validate: false)
    user.send_devise_notification(:reset_password_instructions, raw, {}) if user.errors.empty?
    raw
  end
end
