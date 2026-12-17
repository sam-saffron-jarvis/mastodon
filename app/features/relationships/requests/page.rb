# frozen_string_literal: true

module Relationships::Requests::Page
  Result = Data.define(:accounts, :request_ids)
  CURSOR_TYPE = ActiveModel::Type::Integer.new(limit: 8)

  module_function

  def load(viewer_id, limit:, max_id:, since_id:)
    binds = { viewer_id:, limit: }
    parts = []
    if max_id.present?
      parts << :before
      binds[:max_id] = CURSOR_TYPE.serialize(max_id)
    end
    if since_id.present?
      parts << :after
      binds[:since_id] = CURSOR_TYPE.serialize(since_id)
    end

    rows = Qsql.with { |db| Relationships::Requests::Queries::IncomingPage.variant(*parts).call(db, **binds) }
    Result.new(accounts: rows.map { |row| build_account(row) }, request_ids: rows.map(&:id))
  end

  def build_account(row)
    Account.instantiate(row.account_attributes).tap do |account|
      account.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
      account.preload_user(User.instantiate(row.user_attributes))
    end
  end
  private_class_method :build_account
end
