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

  Related = many(<<~SQL).index_by(:id).skip_if_empty(:ids)
    SELECT {columns}
    FROM statuses s
    WHERE s.id = ANY(:ids::bigint[]) AND s.deleted_at IS NULL
  SQL

  RelatedStatuses = Qsql::Rails.project(Related, 'Status')

  Authors = many(<<~SQL).index_by(:id).skip_if_empty(:ids)
    SELECT a.id,
           to_jsonb(a) - 'private_key' AS attributes,
           row_to_json(stats) AS stats,
           row_to_json(author) AS owner,
           row_to_json(roles) AS role
    FROM accounts a
    LEFT JOIN account_stats stats ON stats.account_id = a.id
    LEFT JOIN LATERAL (
      SELECT id, account_id, role_id, settings FROM users WHERE account_id = a.id LIMIT 1
    ) author ON TRUE
    LEFT JOIN user_roles roles ON roles.id = author.role_id
    WHERE a.id = ANY(:ids::bigint[])
  SQL

  Follows = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM follows WHERE account_id = :account_id AND target_account_id = :target_account_id)
  SQL

  QuoteFilterPayloads = many(<<~SQL).index_by(:id)
    SELECT status.id,
           row_to_json(polls) AS poll,
           (SELECT json_agg(media) FROM media_attachments media WHERE media.status_id = status.id) AS attachments
    FROM unnest(:ids::bigint[], :poll_ids::bigint[]) AS status(id, poll_id)
    LEFT JOIN polls ON polls.id = status.poll_id
  SQL

  Payloads = many(<<~SQL).index_by(:status_id)
    SELECT page.status_id,
           GREATEST(stats.replies_count, 0) AS replies_count,
           GREATEST(stats.reblogs_count, 0) AS reblogs_count,
           GREATEST(stats.favourites_count, 0) AS favourites_count,
           GREATEST(stats.quotes_count, 0) AS quotes_count,
           stats.untrusted_reblogs_count, stats.untrusted_favourites_count,
           row_to_json(polls) AS poll,
           row_to_json(conversations) AS conversation,
           CASE WHEN apps.id IS NOT NULL THEN json_build_object('id', apps.id, 'name', apps.name, 'website', apps.website) END AS application,
           media.attachments,
           CASE WHEN :render_media::boolean AND media.attachments IS NOT NULL THEN COALESCE((
             SELECT TRUE FROM statuses s WHERE s.id = page.status_id AND s.deleted_at IS NULL
           ), FALSE) END AS media_status_kept,
           (SELECT json_agg(mentions) FROM mentions WHERE mentions.status_id = page.status_id AND NOT mentions.silent) AS mentions,
           (SELECT json_agg(tags) FROM statuses_tags edge JOIN tags ON tags.id = edge.tag_id WHERE edge.status_id = page.status_id) AS tags,
           (SELECT json_agg(to_jsonb(tagged) || jsonb_build_object('collection', to_jsonb(collections)))
            FROM tagged_objects tagged
            LEFT JOIN collections ON tagged.object_type = 'Collection' AND collections.id = tagged.object_id
            WHERE tagged.status_id = page.status_id) AS tagged_objects,
           row_to_json(quotes) AS quote,
           row_to_json(card_link) AS card_link,
           row_to_json(card) AS card
    FROM unnest(:ids::bigint[], :poll_ids::bigint[], :conversation_ids::bigint[], :application_ids::bigint[])
         AS page(status_id, poll_id, conversation_id, application_id)
    LEFT JOIN status_stats stats ON stats.status_id = page.status_id
    LEFT JOIN polls ON polls.id = page.poll_id
    LEFT JOIN conversations ON conversations.id = page.conversation_id
    LEFT JOIN oauth_applications apps ON apps.id = page.application_id
    LEFT JOIN LATERAL (
      SELECT json_agg(attachment) AS attachments FROM media_attachments attachment WHERE attachment.status_id = page.status_id
    ) media ON TRUE
    LEFT JOIN quotes ON quotes.status_id = page.status_id
    LEFT JOIN LATERAL (
      SELECT * FROM preview_cards_statuses WHERE status_id = page.status_id LIMIT 1
    ) card_link ON TRUE
    LEFT JOIN preview_cards card ON card.id = card_link.preview_card_id
  SQL
end
