# frozen_string_literal: true

module RelationshipFilterQueries
  extend Qsql::Queries

  fragment :matching, <<~SQL.squish
    FROM accounts a /*edge*/
    WHERE TRUE /*relationship*/ /*domain*/ /*location*/ /*status*/ /*dormant*/
  SQL
  Page = many "SELECT to_jsonb(a) - 'private_key' AS account_attributes {matching} ORDER BY /*activity*/ /*edge_order*/ a.id DESC LIMIT :limit OFFSET :offset"
  Count = value 'SELECT count(*) {matching}'

  [Page, Count].each do |query|
    edge_order = query == Page ? { edge_order: 'f.id DESC,' } : {}
    query.optional(:following, **edge_order, edge: 'JOIN follows f ON f.target_account_id = a.id', relationship: 'AND f.account_id = :account_id AND a.requested_deletion_at IS NULL')
      .optional(:followed_by, **edge_order, edge: 'JOIN follows f ON f.account_id = a.id', relationship: 'AND f.target_account_id = :account_id AND a.requested_deletion_at IS NULL')
      .optional(:mutual, **edge_order, edge: 'JOIN follows f ON f.account_id = a.id', relationship: <<~SQL.squish)
        AND f.target_account_id = :account_id AND a.requested_deletion_at IS NULL
        AND EXISTS (SELECT 1 FROM follows mutual WHERE mutual.account_id = :account_id AND mutual.target_account_id = a.id)
      SQL
      .optional(:invited, relationship: <<~SQL.squish)
        AND EXISTS (SELECT 1 FROM users u JOIN invites i ON i.id = u.invite_id WHERE u.account_id = a.id AND i.user_id = :inviter_id)
      SQL
      .optional(:domain, 'AND lower(a.domain) = lower(:domain)')
      .optional(:local, location: 'AND a.domain IS NULL')
      .optional(:remote, location: 'AND a.domain IS NOT NULL')
      .optional(:moved, status: 'AND a.moved_to_account_id IS NOT NULL')
      .optional(:primary, status: 'AND a.moved_to_account_id IS NULL')
      .optional(:dormant, <<~SQL.squish)
        AND EXISTS (SELECT 1 FROM account_stats s WHERE s.account_id = a.id
                    AND (s.last_status_at IS NULL OR s.last_status_at < :dormant_cutoff))
      SQL
  end
  Page.optional(:active, activity: '(SELECT s.last_status_at FROM account_stats s WHERE s.account_id = a.id) DESC NULLS LAST, a.id DESC,')
end
