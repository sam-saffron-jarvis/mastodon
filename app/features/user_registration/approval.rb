# frozen_string_literal: true

module UserRegistration::Approval
  class << self
    def apply_signup_policy(user)
      user.approved = if review_required?(user)
                        false
                      else
                        open_registrations? || (user.valid_invitation? && user.invite&.bypass_approval?) || user.external?
                      end
      user.disabled ||= !user.approved && Setting.postpone_confirmation_emails
      user.age_verified_at = Time.now.utc if Setting.min_age.present? && user.age_verified_at.nil?
    end

    def reason_required?(user)
      Setting.require_invite_text && !open_registrations? && !user.invite&.bypass_approval? && !user.external? && !user.bypass_registration_checks?
    end

    def approve!(user)
      return if user.approved?

      UserSecurity::LoginAccess.enable!(user) if user.disabled?
      user.update!(approved: true)
      user.reload unless user.confirmed?
      onboard(user) if user.confirmed?
    end

    def confirm_email(user)
      first_confirmation = !user.confirmed?
      user.approved = true if open_registrations? && !review_required?(user)
      result = yield
      after_first_confirmation(user) if first_confirmation
      result
    end

    def confirm_without_token!(user)
      confirm_email(user) do
        user.skip_confirmation!
        user.save!
      end
    end

    private

    def open_registrations?
      Setting.registrations_mode == 'open'
    end

    def review_required?(user)
      ip = user.sign_up_ip
      return true if ip.present? && IpBlock.requires_registration_approval?(ip.to_s)
      return true if email_requires_review?(user, ip)

      account = user.account
      account&.username? && UsernameBlock.matches?(account.username, allow_with_approval: true)
    end

    def email_requires_review?(user, ip)
      domain = user.email_domain
      return false if domain.blank?

      mx_hosts = user.class.skip_mx_check? ? [] : DomainResource.new(domain).mx
      EmailDomainBlock.requires_approval?(mx_hosts + [domain], attempt_ip: ip)
    end

    def after_first_confirmation(user)
      user.reload unless user.approved?
      if user.approved?
        onboard(user)
      else
        StaffNotifications.each_recipient(:manage_users) do |reviewer|
          next unless reviewer.settings['notification_emails.pending_account']

          AdminMailer.with(recipient: reviewer.account).new_pending_account(user).deliver_later
        end
      end
    end

    def onboard(user)
      BootstrapTimelineWorker.perform_async(user.account_id)
      ActivityTracker.increment('activity:accounts:local')
      ActivityTracker.record('activity:logins', user.id)
      UserMailer.welcome(user).deliver_later(wait: 1.hour)
      TriggerWebhookWorker.perform_async('account.approved', 'Account', user.account_id)
    end
  end
end
