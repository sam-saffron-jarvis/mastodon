# frozen_string_literal: true

unless Account.find_by(id: Account::INSTANCE_ACTOR_ID)
  Account.create!(
    {
      id: Account::INSTANCE_ACTOR_ID,
      actor_type: 'Application',
      locked: true,
      username: Account::INSTANCE_ACTOR_USERNAME,
    }
  )
end
