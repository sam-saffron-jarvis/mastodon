# frozen_string_literal: true

class Scheduler::IpCleanupScheduler
  include Sidekiq::Worker

  IP_RETENTION_PERIOD = ENV.fetch('IP_RETENTION_PERIOD', 1.year).to_i.seconds.freeze
  SESSION_RETENTION_PERIOD = ENV.fetch('SESSION_RETENTION_PERIOD', 1.year).to_i.seconds.freeze

  sidekiq_options retry: 0, lock: :until_executed, lock_ttl: 1.day.to_i

  def perform
    clean_ip_columns!
    clean_expired_ip_blocks!
  end

  private

  def clean_ip_columns!
    SessionActivation.revoke_expired(before: SESSION_RETENTION_PERIOD.ago)
    SessionActivation.erase_expired_ips(before: IP_RETENTION_PERIOD.ago)
    UserRegistration::Retention.erase_inactive_signup_ips(before: IP_RETENTION_PERIOD.ago)
    LoginActivity.delete_expired(before: IP_RETENTION_PERIOD.ago)
    Doorkeeper::AccessToken.erase_old_ips(before: IP_RETENTION_PERIOD.ago)
  end

  def clean_expired_ip_blocks!
    IpBlock.remove_expired(Time.now.utc)
  end
end
