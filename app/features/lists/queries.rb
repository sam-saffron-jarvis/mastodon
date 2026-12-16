# frozen_string_literal: true

module Lists
  module Queries
    extend Qsql::Queries

    # Resolve the competing edges and the uniqueness check in one snapshot.
    # A direct follow wins over a pending request; self-members need neither.
    MembershipEligibility = one <<~SQL
      SELECT follow.id AS follow_id, request.id AS follow_request_id,
             EXISTS (SELECT 1 FROM list_accounts
                     WHERE list_id = :list_id AND account_id = :account_id
                       AND id IS DISTINCT FROM :id::bigint) AS taken
      FROM (VALUES (:owner_id::bigint, :account_id::bigint)) AS pair(owner_id, account_id)
      LEFT JOIN follows follow ON follow.account_id = pair.owner_id AND follow.target_account_id = pair.account_id
        AND pair.owner_id <> pair.account_id
      LEFT JOIN follow_requests request ON request.account_id = pair.owner_id AND request.target_account_id = pair.account_id
        AND pair.owner_id <> pair.account_id AND follow.id IS NULL
    SQL

    ContainingFollow = many <<~SQL
      SELECT l.* FROM list_accounts m
      JOIN lists l ON l.id = m.list_id
      WHERE m.follow_id = ANY(:follow_ids::bigint[])
      ORDER BY m.id
    SQL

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
