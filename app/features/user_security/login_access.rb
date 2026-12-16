# frozen_string_literal: true

module UserSecurity::LoginAccess
  def self.disable!(user)
    user.update!(disabled: true)
    user.redis.publish("timeline:system:#{user.account.id}", { event: :kill }.to_json)
  end

  def self.enable!(user)
    user.update!(disabled: false)
    user.send_confirmation_instructions if user.confirmation_sent_at.nil? && user.confirmed_at.nil?
  end
end
