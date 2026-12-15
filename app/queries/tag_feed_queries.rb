# frozen_string_literal: true

module TagFeedQueries
  extend Qsql::Queries

  Statuses = many <<~SQL
    SELECT s.* FROM statuses s JOIN accounts a ON a.id = s.account_id
    WHERE s.deleted_at IS NULL AND s.visibility = 0
      AND a.suspended_at IS NULL AND a.silenced_at IS NULL AND a.requested_deletion_at IS NULL
      /*local*/ /*remote*/ /*exclude_accounts*/ /*exclude_domains*/ /*media*/
      /*any_tags*/ /*all_tags*/ /*none_tags*/ /*max_id*/ /*since_id*/ /*min_id*/
    ORDER BY CASE WHEN :ascending::boolean THEN s.id END ASC, CASE WHEN NOT :ascending::boolean THEN s.id END DESC
    LIMIT :limit
  SQL
  Statuses.optional(:local, 'AND (s.local = TRUE OR s.uri IS NULL)')
    .optional(:remote, 'AND (s.local = FALSE AND s.uri IS NOT NULL)')
    .optional(:exclude_accounts, 'AND s.account_id <> ALL(:excluded_account_ids::bigint[])')
    .optional(:exclude_domains, 'AND (a.domain IS NULL OR a.domain <> ALL(:excluded_domains::text[]))')
    .optional(:media, 'AND EXISTS (SELECT 1 FROM media_attachments m WHERE m.status_id = s.id)')
    .optional(:any_tags, 'AND EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = ANY(:any_tag_ids::bigint[]))')
    .optional(:all_tags, <<~SQL)
      AND NOT EXISTS (
        SELECT 1 FROM unnest(:all_tag_ids::bigint[]) AS t(tag_id)
        WHERE NOT EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = t.tag_id)
      )
    SQL
    .optional(:none_tags, 'AND NOT EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = ANY(:none_tag_ids::bigint[]))')
    .optional(:max_id, 'AND s.id < :max_id')
    .optional(:since_id, 'AND s.id > :since_id')
    .optional(:min_id, 'AND s.id > :min_id')
end
