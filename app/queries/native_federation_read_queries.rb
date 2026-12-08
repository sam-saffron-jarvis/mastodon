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

  # For each Note on the bounded page, match Status#self_replies: the first
  # kept public/unlisted replies by the same account, in ascending ID order.
  # rubocop:disable-next Rails/SquishedSQLHeredocs
  PublicOutbox = many(<<~SQL)
    SELECT s.id, to_jsonb(s) || jsonb_build_object('ordered_media_attachment_ids', s.ordered_media_attachment_ids::text) AS status_attributes,
           CASE WHEN s.reblog_of_id IS NULL THEN (
             SELECT COALESCE(jsonb_agg(jsonb_build_array(reply.id, reply.uri) ORDER BY reply.id), '[]'::jsonb)
             FROM (
               SELECT r.id, r.uri
               FROM statuses r
               WHERE r.in_reply_to_id = s.id AND r.account_id = :account_id
                 AND r.deleted_at IS NULL AND r.visibility IN (0, 1)
               ORDER BY r.id LIMIT :self_replies_limit
             ) reply
           ) END AS self_replies
    FROM (
      SELECT * FROM statuses
      WHERE account_id = :account_id AND deleted_at IS NULL AND visibility IN (0, 1)
        /*before*/ /*after*/
      ORDER BY id /*page_order*/ LIMIT :limit
    ) s
    ORDER BY s.id /*result_order*/
  SQL
  PublicOutbox.optional(:descending, page_order: 'DESC', result_order: 'DESC')
    .optional(:before, 'AND id < :before_id')
    .optional(:after, 'AND id > :after_id')
end
