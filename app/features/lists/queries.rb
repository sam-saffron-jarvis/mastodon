# frozen_string_literal: true

module Lists
  module Queries
    extend Qsql::Queries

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
