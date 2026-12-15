# frozen_string_literal: true

module Relationships::Blocks::Page
  Queries = Relationships::Blocks::Queries

  module_function

  def load(account_id, limit:, max_id:, since_id:)
    parts = []
    binds = { account_id:, limit: }
    if max_id.present?
      parts << :before
      binds[:max_id] = max_id.to_i
    end
    if since_id.present?
      parts << :after
      binds[:since_id] = since_id.to_i
    end

    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      Queries::VisiblePage.variant(*parts).call(db, **binds)
    end
  end

  def target_accounts(page)
    page.map do |row|
      Account.instantiate(row.account_attributes).tap do |account|
        account.preload_user(User.instantiate(row.user_attributes))
        account.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
      end
    end
  end
end
