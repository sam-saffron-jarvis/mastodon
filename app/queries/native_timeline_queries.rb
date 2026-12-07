# frozen_string_literal: true

module NativeTimelineQueries
  extend Qsql::Queries

  fragment :status_with_details, <<~SQL
    SELECT s.id, s.account_id, s.conversation_id, s.reblog_of_id, s.poll_id,
           s.ordered_media_attachment_ids, s.in_reply_to_id, s.in_reply_to_account_id,
           s.reply, s.local, s.uri, s.url, s.created_at, s.updated_at, s.edited_at,
           s.sensitive, s.spoiler_text, s.text, s.visibility, s.language, s.quote_approval_policy,
           GREATEST(stats.replies_count, 0) AS replies_count, GREATEST(stats.reblogs_count, 0) AS reblogs_count,
           GREATEST(stats.favourites_count, 0) AS favourites_count, GREATEST(stats.quotes_count, 0) AS quotes_count,
           stats.untrusted_reblogs_count, stats.untrusted_favourites_count,
           app.name AS application_name, app.website AS application_website,
           q.state AS quote_state, q.legacy AS quote_legacy, q.quoted_account_id, q.quoted_status_id,
           EXISTS (SELECT 1 FROM tagged_objects t
                   WHERE t.status_id = s.id AND t.ap_type = 'FeaturedCollection' AND t.object_id IS NOT NULL) AS featured_collection
    FROM statuses s
    LEFT JOIN status_stats stats ON stats.status_id = s.id
    LEFT JOIN oauth_applications app ON app.id = s.application_id
    LEFT JOIN quotes q ON q.status_id = s.id
    WHERE s.deleted_at IS NULL AND s.id = ANY(:ids)
  SQL

  Page = many(<<~SQL).skip_if_empty(:ids)
    {status_with_details}
    ORDER BY s.id DESC LIMIT :limit
  SQL

  Related = many('{status_with_details}').skip_if_empty(:ids)

  Mentions = many(<<~SQL).group_by(:status_id).skip_if_empty(:ids)
    SELECT id, status_id, account_id FROM mentions
    WHERE status_id = ANY(:ids) AND NOT silent
    ORDER BY id
  SQL

  Tags = many(<<~SQL).group_by(:status_id).skip_if_empty(:ids)
    SELECT st.status_id, t.name
    FROM statuses_tags st JOIN tags t ON t.id = st.tag_id
    WHERE st.status_id = ANY(:ids)
  SQL
end
