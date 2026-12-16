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
      key = [HomeStatusRenderReads.persisted_id(account), HomeStatusRenderReads.persisted_id(other_account)]
      return fallback.call unless key.all?
      @follows.fetch(key) { @follows[key] = HomeStatusRenderReads.following?(account, other_account, &fallback) }
    end

    def everyone_role
      @everyone_role ||= HomeStatusRenderReads.everyone_role
    end

    def with(...)
      HomeStatusRenderReads.with(...)
    end
  end

  # A projected author contributes its database ID rather than a mutable
  # Account. Never memoize draft or multi-target lookups on this page.
  def self.persisted_id(value)
    return value if value.is_a?(Integer)

    value.id if value.is_a?(Account) && value.persisted?
  end

  def self.following?(account, other_account)
    account_id = persisted_id(account)
    target_account_id = persisted_id(other_account)
    return yield unless account_id && target_account_id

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
