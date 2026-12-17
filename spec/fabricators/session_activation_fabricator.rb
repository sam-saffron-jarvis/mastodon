# frozen_string_literal: true

class FabricatedSessionActivation < SessionActivation
  attr_accessor :user

  def save!
    user.save! if user.new_record?
    self.user_id = user.id
    Qsql.source.transaction(connection_owner: ApplicationRecord) do |db|
      token = BrowserSessions.issue_token!(user_id)
      self.access_token_id = token.id
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= created_at
      self.user_agent ||= ''
      row = SessionActivationQueries::Insert.call(db, **attributes.symbolize_keys.except(:id))
      assign_attributes(row.to_h)
    end
  end
end

Fabricator(:session_activation, from: FabricatedSessionActivation) do
  user { Fabricate.build(:user) }
  session_id { sequence(:session_id) { |i| "session_id_#{i}" } }
end
