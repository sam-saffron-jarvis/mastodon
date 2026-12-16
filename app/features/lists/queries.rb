# frozen_string_literal: true

module Lists
  module Queries
    extend Qsql::Queries

    FeedMembers = many <<~SQL
      SELECT m.account_id, stats.last_status_at
      FROM list_accounts m
      JOIN accounts a ON a.id = m.account_id
      LEFT JOIN account_stats stats ON stats.account_id = m.account_id
      WHERE m.list_id = :list_id AND m.follow_id IS NOT NULL /*after*/
      ORDER BY m.account_id
      LIMIT :limit
    SQL
    FeedMembers.optional(:after, 'AND m.account_id > :after_id')

    # Export includes pending and unavailable members; unlike the list members
    # API, an export is a copy of the owner's stored membership preferences.
    ExportMembers = many <<~SQL
      SELECT l.id AS list_id, m.account_id, l.title, a.username, a.domain
      FROM lists l
      JOIN list_accounts m ON m.list_id = l.id
      JOIN accounts a ON a.id = m.account_id
      WHERE l.account_id = :account_id /*after*/
      ORDER BY l.id, m.account_id
      LIMIT :limit
    SQL
    ExportMembers.optional(:after, 'AND (l.id, m.account_id) > (:list_id, :member_id)')
  end
end
