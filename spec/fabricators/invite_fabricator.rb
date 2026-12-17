# frozen_string_literal: true

class FabricatedInvite < Invite
  def save!
    stored = Invite.create_for_user(user, attributes.except('id'))
    raise Mastodon::Persistence::RecordInvalid, stored unless stored.persisted?

    assign_attributes(stored.attributes)
    self
  end
end

Fabricator(:invite, from: FabricatedInvite) do
  user { Fabricate.build(:user) }
  expires_at nil
  max_uses   nil
  uses       0
end
