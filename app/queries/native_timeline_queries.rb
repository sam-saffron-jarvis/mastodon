# frozen_string_literal: true

module NativeTimelineQueries
  extend Qsql::Queries

  fragment :status_details, <<~SQL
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
  SQL

  fragment :status_with_details, <<~SQL
    {status_details}
    WHERE s.deleted_at IS NULL AND s.id = ANY(:ids)
  SQL

  fragment :home_candidates, <<~SQL
    WHERE s.deleted_at IS NULL AND s.id = ANY(:ids)
    /*exclude_direct*/ /*exclude_reblogs*/ /*exclude_quotes*/ /*exclude_replies*/
    ORDER BY s.id /*descending*/ LIMIT :limit
  SQL

  Page = many(<<~SQL).skip_if_empty(:ids)
    {status_details}
    {home_candidates}
  SQL

  Related = many('{status_with_details}').skip_if_empty(:ids)

  # Match Home's bounded preload: one reblog hop from the page, then two quote hops.
  PageGraph = many(<<~SQL).skip_if_empty(:ids)
    WITH page_ids AS MATERIALIZED (
      SELECT s.id, s.reblog_of_id
      FROM statuses s
      {home_candidates}
    ), reblog_ids AS (
      SELECT DISTINCT original.id
      FROM page_ids p
      JOIN statuses original ON original.id = p.reblog_of_id AND original.deleted_at IS NULL
    ), primary_ids AS (
      SELECT id FROM page_ids
      UNION
      SELECT id FROM reblog_ids
    ), quoted_ids AS (
      SELECT DISTINCT quoted.id
      FROM primary_ids p
      JOIN quotes q ON q.status_id = p.id
      JOIN statuses quoted ON quoted.id = q.quoted_status_id AND quoted.deleted_at IS NULL
    ), graph_ids AS (
      SELECT id, min(hop) AS hop
      FROM (
        SELECT id, 0 AS hop FROM page_ids
        UNION ALL
        SELECT id, 1 FROM reblog_ids
        UNION ALL
        SELECT id, 2 FROM quoted_ids
        UNION ALL
        SELECT q.quoted_status_id, 3
        FROM quoted_ids t JOIN quotes q ON q.status_id = t.id
        WHERE q.quoted_status_id IS NOT NULL
      ) candidates
      GROUP BY id
    ), graph_rows AS MATERIALIZED (
      {status_details}
      JOIN graph_ids g ON g.id = s.id
      WHERE s.deleted_at IS NULL
    ), chosen_cards AS (
      -- Keep the card selection in sync with NativeTimelineAttachmentQueries::Cards.
      SELECT DISTINCT ON (pcs.status_id) c.author_account_id
      FROM graph_rows r
      JOIN preview_cards_statuses pcs ON pcs.status_id = r.id
      JOIN preview_cards c ON c.id = pcs.preview_card_id
      ORDER BY pcs.status_id, pcs.preview_card_id
    ), base_account_ids AS (
      SELECT account_id AS id FROM graph_rows
      UNION
      SELECT quoted_account_id FROM graph_rows WHERE quoted_account_id IS NOT NULL
      UNION
      SELECT m.account_id FROM graph_rows r JOIN mentions m ON m.status_id = r.id WHERE NOT m.silent
      UNION
      SELECT author_account_id FROM chosen_cards WHERE author_account_id IS NOT NULL
    ), profile_ids AS (
      SELECT id FROM base_account_ids
      UNION
      SELECT a.moved_to_account_id
      FROM base_account_ids b JOIN accounts a ON a.id = b.id
      WHERE a.moved_to_account_id IS NOT NULL
        AND (a.id = -99 OR (a.requested_deletion_at IS NULL AND a.suspended_at IS NULL))
    ), profiles AS (
      SELECT a.id, a.username, a.domain, a.display_name, a.note, a.fields,
             a.moved_to_account_id, a.requested_deletion_at, a.suspended_at
      FROM profile_ids i JOIN accounts a ON a.id = i.id
    ), poll_options AS (
      SELECT p.id, a.domain, p.options
      FROM polls p
      LEFT JOIN accounts a ON a.id = p.account_id
      WHERE p.id IN (SELECT poll_id FROM graph_rows WHERE poll_id IS NOT NULL)
    )
    SELECT r.*, g.hop = 0 AS page_origin,
           CASE WHEN r.id = first_page.id THEN (
             SELECT COALESCE(jsonb_agg(profiles), '[]'::jsonb) FROM profiles
           ) END AS profile_inputs,
           CASE WHEN r.id = first_page.id THEN (
             SELECT COALESCE(jsonb_agg(poll_options), '[]'::jsonb) FROM poll_options
           ) END AS poll_inputs
    FROM graph_rows r
    JOIN graph_ids g ON g.id = r.id
    CROSS JOIN (SELECT max(id) AS id FROM page_ids) first_page
    ORDER BY g.hop, CASE WHEN g.hop = 0 THEN r.id END DESC, r.id
  SQL

  # Match HomeStatusPage.select_candidates, including its reply status ID comparison (not
  # in_reply_to_account_id) and exclusion of any quote association state.
  [Page, PageGraph].each do |query|
    query.optional(:descending, 'DESC')
         .optional(:exclude_direct, 'AND s.visibility <> 3')
         .optional(:exclude_reblogs, 'AND s.reblog_of_id IS NULL')
         .optional(:exclude_quotes, 'AND NOT EXISTS (SELECT 1 FROM quotes excluded_quote WHERE excluded_quote.status_id = s.id)')
         .optional(:exclude_replies, 'AND (s.in_reply_to_id IS NULL OR s.in_reply_to_id = :viewer_id)')
  end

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
