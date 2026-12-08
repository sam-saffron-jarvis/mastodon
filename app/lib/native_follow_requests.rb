# frozen_string_literal: true

module NativeFollowRequests
  Page = Data.define(:accounts, :request_ids)

  module_function

  def load(viewer_id, limit:, max_id:, since_id:)
    binds = { viewer_id:, limit: }
    parts = []
    if max_id
      parts << :before
      binds[:max_id] = max_id
    end
    if since_id
      parts << :after
      binds[:since_id] = since_id
    end

    rows = Qsql.with { |db| NativeFollowRequestQueries::Page.variant(*parts).call(db, **binds) }
    request_ids = rows.map(&:id)
    # Users have no unique index on account_id. Leave the stock eager loader
    # in charge of choosing a user if that association has multiple rows.
    return unless request_ids.uniq.size == request_ids.size

    Page.new(accounts: rows.map { |row| build_account(row) }, request_ids:)
  end

  def build_account(row)
    Account.instantiate(row.account_attributes).tap do |account|
      account.association(:account_stat).target = row.stat_attributes && AccountStat.instantiate(row.stat_attributes)
      account.association(:user).target = row.user_attributes && User.instantiate(row.user_attributes)
    end
  end
end
