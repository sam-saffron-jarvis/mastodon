# frozen_string_literal: true

module NativeStatusReadQueries
  extend Qsql::Queries

  fragment :public_filters, <<~SQL
    s.deleted_at IS NULL AND s.visibility = 0
    AND a.requested_deletion_at IS NULL AND a.suspended_at IS NULL AND a.silenced_at IS NULL
    AND (NOT :local_only::boolean OR s.local OR s.uri IS NULL)
    AND (NOT :remote_only::boolean OR (NOT s.local AND s.uri IS NOT NULL))
    AND (NOT :only_media::boolean OR EXISTS (SELECT 1 FROM media_attachments m WHERE m.status_id = s.id))
    AND s.account_id <> ALL(:excluded_accounts::bigint[])
    AND (a.domain IS NULL OR a.domain <> ALL(:excluded_domains::varchar[]))
  SQL

  PublicPage = column(<<~SQL)
    SELECT s.id FROM statuses s JOIN accounts a ON a.id = s.account_id
    WHERE {public_filters}
      AND (s.reply = FALSE OR s.in_reply_to_account_id = s.account_id) AND s.reblog_of_id IS NULL
      AND (cardinality(:languages::varchar[]) = 0 OR s.language = ANY(:languages))
      /*before*/ /*after*/
    ORDER BY s.id /*descending*/ LIMIT :limit
  SQL
  PublicPage.optional(:descending, 'DESC').optional(:before, before: 'AND s.id < :before_id').optional(:after, after: 'AND s.id > :after_id')

  Tags = many(<<~SQL)
    SELECT t.id, input.name, t.name AS tag_name
    FROM unnest(:names::varchar[]) input(name) JOIN tags t ON lower(t.name) = lower(input.name)
    ORDER BY t.id
  SQL

  TagPage = column(<<~SQL)
    SELECT s.id FROM statuses s JOIN accounts a ON a.id = s.account_id
    WHERE {public_filters}
      AND EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = ANY(:any_tags::bigint[]))
      AND NOT EXISTS (SELECT 1 FROM unnest(:all_tags::bigint[]) required(tag_id)
                      WHERE NOT EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = required.tag_id))
      AND NOT EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = ANY(:none_tags::bigint[]))
      /*before*/ /*after*/
    ORDER BY s.id /*descending*/ LIMIT :limit
  SQL
  TagPage.optional(:descending, 'DESC').optional(:before, before: 'AND s.id < :before_id').optional(:after, after: 'AND s.id > :after_id')

  OwnedList = value('SELECT id FROM lists WHERE id = :id AND account_id = :viewer_id')

  Interactions = many(<<~SQL)
    WITH interactions AS (
      SELECT id, status_id FROM favourites WHERE account_id = :viewer_id AND NOT :bookmark::boolean
      UNION ALL
      SELECT id, status_id FROM bookmarks WHERE account_id = :viewer_id AND :bookmark
    )
    SELECT i.id, i.status_id FROM interactions i
    JOIN statuses s ON s.id = i.status_id AND s.deleted_at IS NULL
    WHERE TRUE /*before*/ /*after*/
    ORDER BY i.id /*descending*/ LIMIT :limit
  SQL
  Interactions.optional(:descending, 'DESC')
  Interactions.optional(:before, before: 'AND i.id < :before_id').optional(:after, after: 'AND i.id > :after_id')
end
