# frozen_string_literal: true

module UserSecurity::SignInChallenge
  SUSPICIOUS_INACTIVITY_DURATION = 90.days.freeze
  DISABLED_TTL = 96.hours.freeze

  class << self
    def required?(user)
      !disabled?(user) && !user.two_factor_enabled? && user.encrypted_password? &&
        user.current_sign_in_at? && user.current_sign_in_at < SUSPICIOUS_INACTIVITY_DURATION.ago
    end

    def verify_and_clear!(user, token)
      return false if expired?(user) || !Devise.secure_compare(user.sign_in_token, token)

      committed = UserSecurity.with_lock(user.id) do
        owner = User.find(user.id)
        # The first step was accepted for the caller's user snapshot. Do not
        # consume a replaced challenge or accept one a second time.
        next unless owner.updated_at == user.updated_at && !expired?(owner) && Devise.secure_compare(owner.sign_in_token, token)

        clear(owner)
        owner.save!
        owner
      end
      return false unless committed

      user.apply_cleared_sign_in_challenge(committed.updated_at)
      true
    end

    def deliver_if_needed(user, resend:, ip:, user_agent:)
      return unless resend || expired?(user)

      prepare(user)
      user.save
      UserMailer.sign_in_token(user, ip, user_agent, Time.now.utc.to_s).deliver_later!
    end

    def prepare(user)
      user.sign_in_token = Devise.friendly_token(6)
      user.sign_in_token_sent_at = Time.now.utc
    end

    def disable!(user)
      clear(user)
      user.redis.set(disabled_key(user.id), true, ex: DISABLED_TTL.seconds.to_i)
      user.save!
    end

    def enable!(user)
      user.redis.del(disabled_key(user.id))
    end

    def disabled?(user)
      user.redis.exists?(disabled_key(user.id))
    end

    private

    def expired?(user)
      user.sign_in_token_sent_at.nil? || user.sign_in_token_sent_at < 5.minutes.ago
    end

    def clear(user)
      user.sign_in_token = nil
      user.sign_in_token_sent_at = nil
    end

    def disabled_key(user_id)
      "user.#{user_id}.sign_in_token_disabled"
    end
  end
end
