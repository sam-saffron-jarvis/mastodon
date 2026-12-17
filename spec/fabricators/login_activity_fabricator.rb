# frozen_string_literal: true

class FabricatedLoginActivity < LoginActivity
  attr_accessor :user

  def save!
    user.save! if user&.new_record?
    self.user_id = user.id if user
    raise Mastodon::Persistence::RecordInvalid, self unless valid?(:create)

    self.created_at ||= Time.current.floor(6)
    self.user_agent ||= ''
    row = self.class.write { |db| LoginActivityQueries::Insert.call(db, **attributes.symbolize_keys.except(:id)) }
    self.id = row.id
    self.created_at = row.created_at
    self
  end
end

Fabricator(:login_activity, from: FabricatedLoginActivity) do
  user { Fabricate.build(:user) }
  authentication_method 'password'
  success               true
  failure_reason        nil
  ip                    { Faker::Internet.ip_v4_address }
  user_agent            { Faker::Internet.user_agent }
end
