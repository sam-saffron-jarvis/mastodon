# frozen_string_literal: true

module Reblogs::Persistence
  Queries = Reblogs::Queries

  module_function

  def find_owned(account_id, original_id)
    id = Status.cast_id(original_id)
    return unless account_id && id

    Qsql.source.with(connection_owner: ApplicationRecord) { |db| owned_kept(db, account_id, id) }
  end

  def find_or_create(account, original, after_commit:)
    Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, transaction|
      existing = owned_kept(db, account.id, original.id)
      next existing if existing

      boost = Status.create!(account:, reblog: original, **yield)
      transaction.after_commit { after_commit.call(boost) }
      boost
    end
  end

  def require_kept_target!(db, id)
    return if Queries::LockKeptTarget.call(db, id:)

    raise Mastodon::Persistence::InvalidForeignKey, "(reblog_of_id)=(#{id}) is not present in table \"statuses\""
  end

  def owned_kept(db, account_id, reblog_of_id)
    row = Queries::OwnedKept.call(db, account_id:, reblog_of_id:)
    Status.instantiate(row.to_h) if row
  end
  private_class_method :owned_kept
end
