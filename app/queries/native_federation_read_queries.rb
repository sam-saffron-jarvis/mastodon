# frozen_string_literal: true

module NativeFederationReadQueries
  extend Qsql::Queries

  fragment :actor_graph, <<~SQL
    SELECT a.id AS actor_id,
           to_jsonb(a) - 'private_key' || jsonb_build_object('also_known_as', a.also_known_as::text,
                                                            'attribution_domains', a.attribution_domains::text) AS actor,
           to_jsonb(u) || jsonb_build_object('chosen_languages', u.chosen_languages::text,
                                              'otp_backup_codes', u.otp_backup_codes::text) AS owner,
           to_jsonb(d) AS deletion_request, to_jsonb(stats) AS counters
    FROM accounts a
    LEFT JOIN LATERAL (
      SELECT * FROM users WHERE account_id = a.id ORDER BY id LIMIT 1
    ) u ON true
    LEFT JOIN LATERAL (
      SELECT * FROM account_deletion_requests WHERE account_id = a.id ORDER BY id LIMIT 1
    ) d ON true
    LEFT JOIN account_stats stats ON stats.account_id = a.id
    WHERE a.domain IS NULL
  SQL

  ActorById = one(<<~SQL)
    {actor_graph} AND a.id = :id
  SQL

  ActorByUsername = one(<<~SQL)
    {actor_graph} AND lower(a.username) = :username ORDER BY a.id LIMIT 1
  SQL

  Status = one(<<~SQL)
    SELECT to_jsonb(s) || jsonb_build_object('ordered_media_attachment_ids', s.ordered_media_attachment_ids::text) AS status_attributes,
           to_jsonb(q) AS quote_attributes
    FROM statuses s LEFT JOIN quotes q ON q.status_id = s.id
    WHERE s.id = :id AND s.account_id = :account_id AND s.deleted_at IS NULL
  SQL

  PublicOutbox = many(<<~SQL)
    SELECT to_jsonb(s) || jsonb_build_object('ordered_media_attachment_ids', s.ordered_media_attachment_ids::text) AS status_attributes
    FROM statuses s
    WHERE s.account_id = :account_id AND s.deleted_at IS NULL AND s.visibility IN (0, 1)
      /*before*/ /*after*/
    ORDER BY s.id /*descending*/ LIMIT :limit
  SQL
  PublicOutbox.optional(:descending, 'DESC').optional(:before, 'AND s.id < :before_id').optional(:after, 'AND s.id > :after_id')
end
