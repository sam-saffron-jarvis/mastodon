# frozen_string_literal: true

class Scheduler::AutoCloseRegistrationsScheduler
  include Sidekiq::Worker
  include Redisable

  sidekiq_options retry: 0

  # Automatically switch away from open registrations if no
  # moderator had any activity in that period of time
  OPEN_REGISTRATIONS_MODERATOR_THRESHOLD = 1.week + UserTrackingConcern::SIGN_IN_UPDATE_FREQUENCY

  def perform
    return if Rails.configuration.x.email_domains_allowlist.present? || ENV['DISABLE_AUTOMATIC_SWITCHING_TO_APPROVED_REGISTRATIONS'] == 'true'
    return unless Setting.registrations_mode == 'open'

    switch_to_approval_mode! unless active_moderators?
  end

  private

  def active_moderators?
    cutoff = OPEN_REGISTRATIONS_MODERATOR_THRESHOLD.ago
    User.each_with_permissions(:manage_reports).any? do |user|
      user.current_sign_in_at.present? && user.current_sign_in_at >= cutoff
    end
  end

  def switch_to_approval_mode!
    Setting.registrations_mode = 'approved'

    User.each_with_permissions(:manage_settings) do |user|
      AdminMailer.with(recipient_id: user.account_id).auto_close_registrations.deliver_later
    end
  end
end
