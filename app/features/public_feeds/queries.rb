# frozen_string_literal: true

module PublicFeeds
  module Queries
    extend Qsql::Queries

    fragment :statuses_and_authors, 'SELECT s.* FROM statuses s JOIN accounts a ON a.id = s.account_id'
    fragment :available_authors, 'AND a.suspended_at IS NULL AND a.silenced_at IS NULL AND a.requested_deletion_at IS NULL'
    fragment :cursor_order, <<~SQL
      ORDER BY CASE WHEN :ascending::boolean THEN s.id END ASC, CASE WHEN NOT :ascending::boolean THEN s.id END DESC
      LIMIT :limit
    SQL

    PublicStatuses = many <<~SQL
      {statuses_and_authors}
      WHERE s.deleted_at IS NULL AND s.visibility = 0
        {available_authors}
        /*without_replies*/ /*without_reblogs*/ /*local*/ /*remote*/
        /*exclude_accounts*/ /*exclude_domains*/ /*media*/ /*languages*/
        /*max_id*/ /*since_id*/ /*min_id*/ /*discoverable*/ /*preview_card*/
      {cursor_order}
    SQL
    PublicStatuses
      .optional(:without_replies, 'AND (s.reply = FALSE OR s.in_reply_to_account_id = s.account_id)')
      .optional(:without_reblogs, 'AND s.reblog_of_id IS NULL')
      .optional(:local, 'AND (s.local = TRUE OR s.uri IS NULL)')
      .optional(:remote, 'AND (s.local = FALSE AND s.uri IS NOT NULL)')
      .optional(:exclude_accounts, 'AND NOT (s.account_id = ANY(:excluded_account_ids::bigint[]))')
      .optional(:exclude_domains, 'AND (a.domain IS NULL OR NOT (a.domain = ANY(:excluded_domains::text[])))')
      .optional(:media, 'AND EXISTS (SELECT 1 FROM media_attachments ma WHERE ma.status_id = s.id)')
      .optional(:languages, 'AND s.language = ANY(:languages::text[])')
      .optional(:discoverable, <<~SQL)
        AND a.discoverable AND a.moved_to_account_id IS NULL
        AND EXISTS (SELECT 1 FROM account_stats stats WHERE stats.account_id = a.id)
        AND (a.domain IS NOT NULL OR EXISTS (
          SELECT 1 FROM users u WHERE u.account_id = a.id AND u.approved AND u.confirmed_at IS NOT NULL
        ))
      SQL
      .optional(:preview_card, 'AND EXISTS (SELECT 1 FROM preview_cards_statuses pcs WHERE pcs.status_id = s.id AND pcs.preview_card_id = :preview_card_id)')

    TaggedStatuses = many <<~SQL
      {statuses_and_authors}
      WHERE s.deleted_at IS NULL AND s.visibility = 0
        {available_authors}
        /*local*/ /*remote*/ /*exclude_accounts*/ /*exclude_domains*/ /*media*/
        AND EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = ANY(:any_tag_ids::bigint[]))
        /*all_tags*/ /*none_tags*/ /*max_id*/ /*since_id*/ /*min_id*/
      {cursor_order}
    SQL
    TaggedStatuses.optional(:local, 'AND (s.local = TRUE OR s.uri IS NULL)')
      .optional(:remote, 'AND (s.local = FALSE AND s.uri IS NOT NULL)')
      .optional(:exclude_accounts, 'AND s.account_id <> ALL(:excluded_account_ids::bigint[])')
      .optional(:exclude_domains, 'AND (a.domain IS NULL OR a.domain <> ALL(:excluded_domains::text[]))')
      .optional(:media, 'AND EXISTS (SELECT 1 FROM media_attachments m WHERE m.status_id = s.id)')
      .optional(:all_tags, <<~SQL)
        AND NOT EXISTS (
          SELECT 1 FROM unnest(:all_tag_ids::bigint[]) AS t(tag_id)
          WHERE NOT EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = t.tag_id)
        )
      SQL
      .optional(:none_tags, 'AND NOT EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = ANY(:none_tag_ids::bigint[]))')

    [PublicStatuses, TaggedStatuses].each do |query|
      query.optional(:max_id, 'AND s.id < :max_id')
        .optional(:since_id, 'AND s.id > :since_id')
        .optional(:min_id, 'AND s.id > :min_id')
    end

    MatchingTagIds = many <<~SQL
      SELECT id, lower(name) = ANY(:any_names::varchar[]) AS matches_any,
                 lower(name) = ANY(:all_names::varchar[]) AS matches_all,
                 lower(name) = ANY(:none_names::varchar[]) AS matches_none
      FROM tags WHERE lower(name) = ANY(:names::varchar[])
    SQL
  end
end
