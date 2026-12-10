# frozen_string_literal: true

module NativeFollowReadQueries
  extend Qsql::Queries

  # The edge predicates only narrow this target-read substitution. The service
  # must make its own existing/pending decisions later, in the stock order.
  Target = one <<~SQL
    SELECT to_jsonb(a) - 'private_key' || jsonb_build_object('also_known_as', a.also_known_as::text,
                                                           'attribution_domains', a.attribution_domains::text) AS account_attributes,
           to_jsonb(u) || jsonb_build_object('chosen_languages', u.chosen_languages::text,
                                            'otp_backup_codes', u.otp_backup_codes::text) AS user_attributes
    FROM accounts a
    JOIN users u ON u.account_id = a.id
    WHERE a.id = :target_id AND a.id <> :actor_id
      AND a.domain IS NULL AND NOT a.locked AND a.protocol IS DISTINCT FROM :activitypub_protocol
      AND a.requested_deletion_at IS NULL AND a.suspended_at IS NULL AND a.moved_to_account_id IS NULL
      AND NOT EXISTS (SELECT 1 FROM users other WHERE other.account_id = a.id AND other.id <> u.id)
      AND NOT EXISTS (SELECT 1 FROM follows f WHERE f.account_id = :actor_id AND f.target_account_id = a.id)
      AND NOT EXISTS (SELECT 1 FROM follow_requests r WHERE r.account_id = :actor_id AND r.target_account_id = a.id)
  SQL

  Blocking = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM blocks WHERE account_id = :account_id AND target_account_id = :target_account_id)
  SQL

  DomainBlockingLocal = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM account_domain_blocks WHERE account_id = :account_id AND domain IS NULL)
  SQL

  FollowingAnyone = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM follows WHERE account_id = :account_id)
  SQL

  FindPair = one <<~SQL
    SELECT to_jsonb(f) || jsonb_build_object('languages', f.languages::text) AS follow_attributes
    FROM follows f
    WHERE f.account_id = :account_id AND f.target_account_id = :target_account_id
    LIMIT 1
  SQL

  # Keep the validator's SELECT separate from the finder and INSERT. Its
  # column and row shape also serve the stock Rails query cache.
  ValidatePair = tuples 'SELECT 1 AS one FROM "follows" WHERE "follows"."account_id" = :account_id AND "follows"."target_account_id" = :target_account_id LIMIT :limit'

  # An idle direct session can substitute only when its visible relation and
  # role settings match the stock boot writer. NULL declines before reading
  # the pair; false is a genuine absence.
  ValidateDirectPair = one <<~SQL
    SELECT CASE WHEN current_database()::text = :database_name AND current_user::text = :role_name
                  AND current_setting('search_path') = :search_path AND current_setting('row_security') = :row_security
                  AND pg_my_temp_schema() = 0 AND NOT pg_is_in_recovery()
                  AND current_setting('transaction_read_only') = 'off' AND current_setting('transaction_isolation') = 'read committed'
                  AND EXISTS (SELECT 1 FROM pg_catalog.pg_class c
                              WHERE c.oid = to_regclass('follows') AND c.oid::bigint = :relation_oid
                                AND c.relkind = 'r' AND NOT c.relrowsecurity AND NOT c.relforcerowsecurity)
                THEN EXISTS (SELECT 1 FROM follows WHERE account_id = :account_id AND target_account_id = :target_account_id)
           END AS duplicate
  SQL

  FindAccountStat = one <<~SQL
    SELECT to_jsonb(s) AS stat_attributes
    FROM account_stats s
    WHERE s.account_id = :account_id
    LIMIT 1
  SQL
end
