# frozen_string_literal: true

module NativeAccountStatusQueries
  extend Qsql::Queries

  AccountAccess = one <<~SQL
    SELECT (a.id <> -99 AND a.suspended_at IS NOT NULL) AS unavailable,
           EXISTS (SELECT 1 FROM follows WHERE account_id = :viewer_id AND target_account_id = a.id) AS following,
           (EXISTS (SELECT 1 FROM blocks WHERE account_id = a.id AND target_account_id = :viewer_id) OR
            EXISTS (SELECT 1 FROM account_domain_blocks WHERE account_id = a.id AND domain = :viewer_domain::varchar)) AS blocked
    FROM accounts a WHERE a.id = :account_id AND a.requested_deletion_at IS NULL
  SQL

  ExcludedAccounts = column <<~SQL
    SELECT target_account_id FROM blocks WHERE account_id = :viewer_id
    UNION ALL SELECT account_id FROM blocks WHERE target_account_id = :viewer_id
    UNION ALL SELECT target_account_id FROM mutes WHERE account_id = :viewer_id
  SQL

  ExcludedDomains = column 'SELECT domain FROM account_domain_blocks WHERE account_id = :viewer_id'

  fragment :pin_join, 'JOIN status_pins p ON p.status_id = s.id AND p.account_id = :account_id'

  fragment :account_page, <<~SQL
    FROM statuses s
    /*pin_join*/
    WHERE s.account_id = :account_id AND s.deleted_at IS NULL
      AND (s.visibility = ANY(:visibilities::integer[]) OR
           (s.visibility = ANY(:mention_visibilities::integer[]) AND EXISTS (
             SELECT 1 FROM mentions m WHERE m.status_id = s.id AND m.account_id = :viewer_id
           )))
      AND (NOT :exclude_replies::boolean OR NOT s.reply OR s.in_reply_to_account_id = s.account_id)
      AND (NOT :exclude_reblogs::boolean OR s.reblog_of_id IS NULL)
      AND (NOT :only_media::boolean OR (
        (s.ordered_media_attachment_ids IS NULL OR cardinality(s.ordered_media_attachment_ids) > 0) AND
        EXISTS (SELECT 1 FROM media_attachments m WHERE m.status_id = s.id AND m.account_id = :account_id)
      ))
      AND (:tag::text IS NULL OR EXISTS (
        SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = (
          SELECT id FROM tags WHERE lower(name) = lower(:tag) ORDER BY id LIMIT 1
        )
      ))
      /*boosts*/ /*before*/ /*after*/
    ORDER BY /*pin_order*/ s.id /*direction*/
    LIMIT :limit
  SQL
  fragment :boost_visibility, <<~SQL
    AND (s.reblog_of_id IS NULL OR EXISTS (
      SELECT 1 FROM statuses r LEFT JOIN accounts a ON a.id = r.account_id
      WHERE r.id = s.reblog_of_id AND r.deleted_at IS NULL
        AND r.account_id <> ALL(:excluded_accounts::bigint[])
        AND (a.domain IS NULL OR a.domain <> ALL(:excluded_domains::text[]))
    ) OR (
      cardinality(:excluded_accounts::bigint[]) = 0 AND NOT EXISTS (
        SELECT 1 FROM statuses r WHERE r.id = s.reblog_of_id AND r.deleted_at IS NULL
      )
    ))
  SQL

  Page = column('SELECT s.id {account_page}')
  PageRows = many('SELECT s.* {account_page}')

  [Page, PageRows].each do |query|
    query.optional(:pinned, pin_join: '{pin_join}', pin_order: 'p.created_at DESC,', direction: 'DESC')
    query.optional(:pinned_up, pin_join: '{pin_join}', direction: 'ASC')
    query.optional(:pinned_filtered, pin_join: '{pin_join}', direction: 'DESC')
    query.optional(:up, direction: 'ASC')
    query.optional(:down, direction: 'DESC')
    query.optional(:before, 'AND s.id < :before_id')
    query.optional(:after, 'AND s.id > :after_id')
    query.optional(:boosts, '{boost_visibility}')
  end
end
