# frozen_string_literal: true

module Relationships
  module Reads
    module Queries
      extend Qsql::Queries

      # Match the unordered stock target scan, rather than sorting or joining the
      # input IDs. Plan using their actual values as for a literal IN expression.
      # rubocop:disable-next Rails/SquishedSQLHeredocs
      RelationshipTargets = many(<<~SQL).optional(:without_suspended, 'AND suspended_at IS NULL').skip_if_empty(:ids).custom_plan
        SELECT id, domain FROM accounts
        WHERE requested_deletion_at IS NULL AND id = ANY(:ids::bigint[]) /*without_suspended*/
      SQL

      FamiliarFollowerTargets = many(<<~SQL).skip_if_empty(:ids).custom_plan
        SELECT id, hide_collections FROM accounts
        WHERE requested_deletion_at IS NULL AND suspended_at IS NULL AND id = ANY(:ids::bigint[])
      SQL

      FamiliarFollowers = many(<<~SQL).group_by(:target_account_id).skip_if_empty(:ids)
        SELECT f.target_account_id, to_jsonb(a) - 'private_key' AS account_attributes, to_jsonb(s) AS stat_attributes
        FROM follows f JOIN accounts a ON a.id = f.account_id
        LEFT JOIN account_stats s ON s.account_id = a.id
        WHERE f.target_account_id = ANY(:ids::bigint[]) AND a.hide_collections IS NOT TRUE
          AND EXISTS (SELECT 1 FROM follows mine WHERE mine.account_id = :viewer_id AND mine.target_account_id = a.id)
        ORDER BY f.id ASC
      SQL

      BetweenAccounts = many(<<~SQL).skip_if_empty(:ids)
        SELECT a.id, f.id IS NOT NULL AS following, f.show_reblogs, f.notify, f.languages,
               rf.id IS NOT NULL AS followed_by, b.id IS NOT NULL AS blocking, rb.id IS NOT NULL AS blocked_by,
               m.id IS NOT NULL AS muting, m.hide_notifications, m.expires_at,
               q.id IS NOT NULL AS requested, q.show_reblogs AS requested_reblogs, q.notify AS requested_notify,
               q.languages AS requested_languages, rq.id IS NOT NULL AS requested_by,
               p.id IS NOT NULL AS endorsed, n.id IS NOT NULL AS noted, n.comment
        FROM accounts a
        LEFT JOIN follows f ON f.account_id = :viewer_id AND f.target_account_id = a.id
        LEFT JOIN follows rf ON rf.account_id = a.id AND rf.target_account_id = :viewer_id
        LEFT JOIN blocks b ON b.account_id = :viewer_id AND b.target_account_id = a.id
        LEFT JOIN blocks rb ON rb.account_id = a.id AND rb.target_account_id = :viewer_id
        LEFT JOIN mutes m ON m.account_id = :viewer_id AND m.target_account_id = a.id
        LEFT JOIN follow_requests q ON q.account_id = :viewer_id AND q.target_account_id = a.id
        LEFT JOIN follow_requests rq ON rq.account_id = a.id AND rq.target_account_id = :viewer_id
        LEFT JOIN account_pins p ON p.account_id = :viewer_id AND p.target_account_id = a.id
        LEFT JOIN account_notes n ON n.account_id = :viewer_id AND n.target_account_id = a.id
        WHERE a.id = ANY(:ids::bigint[])
      SQL

      BlockedDomains = column 'SELECT domain FROM account_domain_blocks WHERE account_id = :viewer_id AND domain = ANY(:domains::varchar[])'

      fragment :policy_columns, <<~SQL
        targets.id, f.id IS NOT NULL AS following, f.show_reblogs, f.notify, f.languages,
        rb.id IS NOT NULL AS blocked_by
      SQL

      fragment :policy_source, <<~SQL
        FROM unnest(:ids::bigint[]) AS targets(id)
        LEFT JOIN follows f ON f.account_id = :viewer_id AND f.target_account_id = targets.id
        LEFT JOIN blocks rb ON rb.account_id = targets.id AND rb.target_account_id = :viewer_id
      SQL

      Policies = many(<<~SQL).skip_if_empty(:ids)
        SELECT {policy_columns}, b.id IS NOT NULL AS blocking,
               m.id IS NOT NULL AS muting, m.hide_notifications, m.expires_at
        {policy_source}
        LEFT JOIN blocks b ON b.account_id = :viewer_id AND b.target_account_id = targets.id
        LEFT JOIN mutes m ON m.account_id = :viewer_id AND m.target_account_id = targets.id
      SQL

      FollowAndIncomingBlockPolicies = many(<<~SQL).skip_if_empty(:ids)
        SELECT {policy_columns} {policy_source}
      SQL

      FollowsAny = value <<~SQL
        SELECT EXISTS (SELECT 1 FROM follows WHERE account_id = :viewer_id)
      SQL

      Following = value(<<~SQL).optional(:without_reblogs, 'AND show_reblogs = FALSE')
        SELECT EXISTS (
          SELECT 1 FROM follows WHERE account_id = :viewer_id AND target_account_id = ANY(:ids::bigint[]) /*without_reblogs*/
        )
      SQL

      Blocking = value <<~SQL
        SELECT EXISTS (
          SELECT 1 FROM blocks WHERE account_id = :viewer_id AND target_account_id = ANY(:ids::bigint[])
        )
      SQL

      BlockedBy = value <<~SQL
        SELECT EXISTS (
          SELECT 1 FROM blocks WHERE target_account_id = :viewer_id AND account_id = ANY(:ids::bigint[])
        )
      SQL
    end
  end
end
