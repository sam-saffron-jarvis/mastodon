# frozen_string_literal: true

class FabricatedIdentity < Identity
  attr_accessor :user

  def save!
    user.save! if user&.new_record?
    self.user_id = user.id if user
    raise Mastodon::Persistence::RecordInvalid, self unless valid?

    self.created_at ||= Time.current.floor(6)
    self.updated_at ||= created_at
    row = self.class.write { |db| IdentityQueries::Insert.call(db, **attributes.symbolize_keys.except(:id)) }
    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self
  end
end

Fabricator(:identity, from: FabricatedIdentity) do
  user { Fabricate.build(:user) }
  provider 'MyString'
  uid { sequence(:uid) { |i| "uid_string_#{i}" } }
end
