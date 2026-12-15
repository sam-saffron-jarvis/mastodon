# frozen_string_literal: true

# These reads belong to serialization, not feed selection or bearer auth.
module HomeStatusRenderReads
  # Construct only after loading the page, once per render. Neither auth nor
  # the next request may borrow these viewer-specific answers.
  class Page
    def initialize
      @follows = {}
    end

    def following?(account, other_account, &fallback)
      return fallback.call unless account&.persisted? && other_account.is_a?(Account) && other_account.persisted?

      key = [account.id, other_account.id]
      @follows.fetch(key) { @follows[key] = HomeStatusRenderReads.following?(account, other_account, &fallback) }
    end

    def everyone_role
      @everyone_role ||= HomeStatusRenderReads.everyone_role
    end

    def with(...)
      HomeStatusRenderReads.with(...)
    end
  end

  def self.following?(account, other_account)
    return yield unless account&.persisted? && other_account.is_a?(Account) && other_account.persisted?

    account_id = account.id
    target_account_id = other_account.id
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      HomeStatusPageQueries::Follows.call(db, account_id:, target_account_id:) || false
    end
  end

  def self.everyone_role
    row = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NativeApiAuthQueries::FindEveryone.call(db, id: UserRole::EVERYONE_ROLE_ID)
    end
    if row
      UserRole.instantiate(row.to_h.stringify_keys)
    else
      UserRole.create_everyone!
    end
  end

  def self.with(connection_owner:)
    Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
  end
end
