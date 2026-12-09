# frozen_string_literal: true

module HomeStatusPageQueries
  extend Qsql::Queries

  fragment :columns, <<~SQL
    s.id, s.account_id, s.application_id, s.conversation_id, s.created_at,
    s.deleted_at, s.edited_at, s.fetched_replies_at, s.in_reply_to_account_id,
    s.in_reply_to_id, s.language, s.local, s.ordered_media_attachment_ids,
    s.poll_id, s.quote_approval_policy, s.reblog_of_id, s.reply, s.sensitive,
    s.spoiler_text, s.text, s.trendable, s.updated_at, s.uri, s.url, s.visibility
  SQL

  fragment :kept_feed_members, <<~SQL
    FROM statuses s
    WHERE s.deleted_at IS NULL AND s.id = ANY(:ids::bigint[])
      AND (NOT :exclude_direct::boolean OR s.visibility <> 3)
      AND (NOT :exclude_reblogs::boolean OR s.reblog_of_id IS NULL)
      AND (NOT :exclude_quotes::boolean OR NOT EXISTS (SELECT 1 FROM quotes q WHERE q.status_id = s.id))
      AND (NOT :exclude_replies::boolean OR s.in_reply_to_id IS NULL OR s.in_reply_to_id = :account_id::bigint)
  SQL

  Newest = many <<~SQL
    SELECT {columns}
    {kept_feed_members}
    ORDER BY s.id DESC LIMIT :limit::integer
  SQL

  OldestWindow = many <<~SQL
    SELECT page.* FROM (
      SELECT {columns}
      {kept_feed_members}
      ORDER BY s.id ASC LIMIT :limit::integer
    ) page
    ORDER BY page.id DESC
  SQL

  Stats = many(<<~SQL).index_by(:status_id)
    SELECT status_id, GREATEST(replies_count, 0) AS replies_count,
           GREATEST(reblogs_count, 0) AS reblogs_count,
           GREATEST(favourites_count, 0) AS favourites_count,
           GREATEST(quotes_count, 0) AS quotes_count,
           untrusted_reblogs_count, untrusted_favourites_count
    FROM status_stats WHERE status_id = ANY(:ids::bigint[])
  SQL
end
