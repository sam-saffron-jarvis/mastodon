# frozen_string_literal: true

module AccountMaintenance
  module Queries
    extend Qsql::Queries

    fragment :accounts, "SELECT a.id, to_jsonb(a) - 'private_key' AS account_attributes FROM accounts a"
    fragment :active_local, 'WHERE a.domain IS NULL AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL'
    fragment :prunable, <<~SQL
      WHERE a.domain IS NOT NULL AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL AND a.silenced_at IS NULL
      AND a.actor_type NOT IN ('Application', 'Service', 'Group')
      AND NOT EXISTS (SELECT 1 FROM mentions m WHERE m.account_id = a.id)
      AND NOT EXISTS (SELECT 1 FROM favourites f WHERE f.account_id = a.id)
      AND NOT EXISTS (SELECT 1 FROM statuses s WHERE s.account_id = a.id)
      AND NOT EXISTS (SELECT 1 FROM follows f WHERE f.account_id = a.id)
      AND NOT EXISTS (SELECT 1 FROM follows f WHERE f.target_account_id = a.id)
      AND NOT EXISTS (SELECT 1 FROM blocks b WHERE b.account_id = a.id)
      AND NOT EXISTS (SELECT 1 FROM blocks b WHERE b.target_account_id = a.id)
      AND NOT EXISTS (SELECT 1 FROM mutes m WHERE m.target_account_id = a.id)
      AND NOT EXISTS (SELECT 1 FROM reports r WHERE r.target_account_id = a.id)
      AND NOT EXISTS (SELECT 1 FROM follow_requests r WHERE r.account_id = a.id)
      AND NOT EXISTS (SELECT 1 FROM follow_requests r WHERE r.target_account_id = a.id)
    SQL
    fragment :searchable, <<~SQL
      WHERE a.suspended_at IS NULL AND a.requested_deletion_at IS NULL AND a.moved_to_account_id IS NULL
        AND (a.domain IS NOT NULL OR EXISTS (
          SELECT 1 FROM users u WHERE u.account_id = a.id AND u.approved AND u.confirmed_at IS NOT NULL
        ))
    SQL

    ActiveLocalCount = value 'SELECT count(*) FROM accounts a {active_local}'
    ActiveLocal = many '{accounts} {active_local} /*after*/ ORDER BY a.id LIMIT :limit'
    RemoteCount = value 'SELECT count(*) FROM accounts a WHERE a.domain IS NOT NULL /*domain*/'
    Remote = many '{accounts} WHERE a.domain IS NOT NULL /*domain*/ /*after*/ ORDER BY a.id LIMIT :limit'
    PrunableCount = value 'SELECT count(*) FROM accounts a {prunable}'
    Prunable = many '{accounts} {prunable} /*after*/ ORDER BY a.id LIMIT :limit'
    OnDomains = many '{accounts} WHERE a.domain = ANY(:domains::varchar[]) /*after*/ ORDER BY a.id LIMIT :limit'
    Searchable = many '{accounts} {searchable} /*except*/ /*after*/ ORDER BY a.id LIMIT :limit'
    Searchable.optional(:except, 'AND a.id <> :except_id')
    [ActiveLocal, Remote, Prunable, OnDomains, Searchable].each do |query|
      query.optional(:after, 'AND a.id > :after_id')
    end
    [RemoteCount, Remote].each { |query| query.optional(:domain, 'AND lower(a.domain) = lower(:domain)') }

    # Snapshot the cull order before deletions change the domain ranks. Keep only
    # IDs for the whole run; verify eligibility again when loading each batch.
    CullIds = column <<~SQL
      SELECT a.id FROM accounts a WHERE a.domain IS NOT NULL AND a.protocol = 1 /*domains*/
      ORDER BY row_number() OVER (PARTITION BY a.domain ORDER BY a.id), a.domain
    SQL
    CullRows = many <<~SQL
      {accounts} WHERE a.domain IS NOT NULL AND a.protocol = 1 /*domains*/ AND a.id = ANY(:ids::bigint[])
    SQL
    [CullIds, CullRows].each { |query| query.optional(:domains, 'AND a.domain = ANY(:domains::varchar[])') }
  end
end
