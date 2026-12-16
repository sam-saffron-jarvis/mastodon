# frozen_string_literal: true

module UserRegistration::EmailConfirmation
  class << self
    def resend(model, attributes)
      user = pending_email_owner(model, attributes) if model.reconfirmable
      user ||= model.find_or_initialize_with_errors(model.confirmation_keys, attributes, :not_found)
      user.resend_confirmation_instructions if user.persisted?
      user
    end

    def by_token(model, token)
      return missing_user(model, :blank) if token.blank?

      user = model.find_first_by_auth_conditions(confirmation_token: token)
      unless user
        digest = model.token_digest(:confirmation_token, token)
        user = digest && model.find_by(confirmation_token: digest)
      end
      return missing_user(model, :invalid) unless user

      user.confirm if user.persisted?
      user
    end

    def confirm(user, ensure_valid:)
      if user.confirmed? && !user.pending_reconfirmation?
        user.errors.add(:email, :already_confirmed)
        return false
      end
      if user.confirmation_period_expired?
        period = Devise::TimeInflector.time_ago_in_words(user.class.confirm_within.ago)
        user.errors.add(:email, :confirmation_period_expired, period:)
        return false
      end

      UserRegistration::Approval.confirm_email(user) do
        user.confirmed_at = Time.now.utc
        if user.pending_reconfirmation?
          user.skip_reconfirmation!
          user.email = user.unconfirmed_email
          user.unconfirmed_email = nil
          user.save(validate: true)
        else
          user.save(validate: ensure_valid)
        end
      end
    end

    def prepare_email_change(user, bypass:)
      return false if bypass || !user.class.reconfirmable || !user.persisted? || !user.will_save_change_to_email? || user.email.blank?

      user.unconfirmed_email = user.email
      user[:email] = user.email_was
      user.confirmation_token = nil
      user.generate_confirmation_token
      true
    end

    def notify_email_change(user, reconfirmation:, skip_email_changed:)
      if reconfirmation && (user.email.present? || user.unconfirmed_email.present?)
        user.send_reconfirmation_instructions
        user.send_devise_notification(:email_changed, to: user.email) if user.class.send_email_changed_notification
      elsif user.saved_change_to_email? && !skip_email_changed && user.class.send_email_changed_notification
        user.send_devise_notification(:email_changed, to: user.email_before_last_save)
      end
    end

    private

    def pending_email_owner(model, attributes)
      attributes.try(:permit!) if attributes.respond_to?(:permit!)
      raw = attributes.respond_to?(:to_h) ? attributes.to_h : (attributes || {})
      email = raw.symbolize_keys[:email]
      return if email.blank?

      row = model.read { |db| UserRegistration::Queries::FindByUnconfirmedEmail.call(db, email: email.to_s.strip) }
      model.instantiate(row&.user_attributes)
    end

    def missing_user(model, error)
      model.new.tap { |record| record.errors.add(:confirmation_token, error) }
    end
  end
end
