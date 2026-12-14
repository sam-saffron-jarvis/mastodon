# frozen_string_literal: true

# These reads belong to serialization, not feed selection or bearer auth.
module HomeStatusRenderReads
  def self.following?(account, other_account)
    return yield unless account&.persisted? && other_account.is_a?(Account) && other_account.persisted?

    account_id = account.id
    target_account_id = other_account.id
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      HomeStatusPageQueries::Follows.call(db, account_id:, target_account_id:) || false
    end
  end

  def self.everyone_role
    if block_given?
      row = yield
      return row && UserRole.instantiate(row.to_h.stringify_keys)
    end

    row = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NativeApiAuthQueries::FindEveryone.call(db, id: UserRole::EVERYONE_ROLE_ID)
    end
    if row
      UserRole.instantiate(row.to_h.stringify_keys)
    else
      UserRole.create_everyone! if UserRole.respond_to?(:create_everyone!)
    end
  end

  def self.read_quote_create(_model)
    Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
  rescue Qsql::SchemaMismatch, PG::InvalidSqlStatementName, PG::DuplicatePstatement, PG::QueryCanceled
    nil
  end

  def self.with(connection_owner:)
    Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
  end
end
