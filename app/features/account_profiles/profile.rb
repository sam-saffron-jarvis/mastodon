# frozen_string_literal: true

module AccountProfiles
  module Profile
    module_function

    def find!(id)
      cast_id = Account.cast_id(id)
      row = Account.read { |db| Queries::Profile.call(db, id: cast_id) } if cast_id
      raise Mastodon::Persistence::RecordNotFound unless row

      account = Account.instantiate(row.account_attributes)
      account.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
      owner = User.instantiate(row.owner_attributes) if row.owner_attributes
      account.preload_user(owner)
      if owner
        owner.preload_account(account)
        # A missing Everyone role must still be initialized lazily by User#role.
        owner.preload_role(UserRole.instantiate(row.role_attributes)) if row.role_attributes
      end
      account
    end
  end
end
