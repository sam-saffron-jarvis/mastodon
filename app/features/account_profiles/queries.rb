# frozen_string_literal: true

module AccountProfiles
  module Queries
    extend Qsql::Queries

    VisibleByIds = many <<~SQL
      SELECT to_jsonb(a) - 'private_key' AS account_attributes
      FROM accounts a
      WHERE a.id = ANY(:ids::bigint[]) AND a.requested_deletion_at IS NULL
        AND (a.domain IS NOT NULL OR EXISTS (
          SELECT 1 FROM users u WHERE u.account_id = a.id AND u.approved AND u.confirmed_at IS NOT NULL
        ))
    SQL

    # Page the relationship, not the profile. Filter the viewer's exclusions
    # before LIMIT so hidden rows do not strand the following page.
    fragment :edge_columns, <<~SQL.squish
      f.id AS follow_id, to_jsonb(a) - 'private_key' AS account_attributes, to_jsonb(stats) AS stat_attributes
    SQL
    Followers = many <<~SQL
      SELECT {edge_columns} FROM follows f JOIN accounts a ON a.id = f.account_id
      LEFT JOIN account_stats stats ON stats.account_id = a.id
      WHERE f.target_account_id = :account_id /*exclude*/ /*before*/ /*after*/
      ORDER BY f.id DESC LIMIT :limit
    SQL
    Following = many <<~SQL
      SELECT {edge_columns} FROM follows f JOIN accounts a ON a.id = f.target_account_id
      LEFT JOIN account_stats stats ON stats.account_id = a.id
      WHERE f.account_id = :account_id /*exclude*/ /*before*/ /*after*/
      ORDER BY f.id DESC LIMIT :limit
    SQL
    [Followers, Following].each do |query|
      query.optional(:exclude, 'AND a.id <> ALL(:exclude::bigint[])')
           .optional(:before, 'AND f.id < :max_id')
           .optional(:after, 'AND f.id > :since_id')
    end

    Profile = one(<<~SQL)
      SELECT to_jsonb(a) - 'private_key' AS account_attributes,
             to_jsonb(stats) AS stat_attributes,
             to_jsonb(owner) AS owner_attributes,
             to_jsonb(role) AS role_attributes
      FROM accounts a
      LEFT JOIN account_stats stats ON stats.account_id = a.id
      LEFT JOIN LATERAL (
        SELECT id, account_id, role_id, settings, approved, confirmed_at
        FROM users WHERE account_id = a.id ORDER BY id LIMIT 1
      ) owner ON a.domain IS NULL
      LEFT JOIN user_roles role ON role.id = COALESCE(owner.role_id, -99) AND owner.id IS NOT NULL
      WHERE a.id = :id AND a.requested_deletion_at IS NULL
    SQL

    DirectoryPage = many(<<~SQL)
      SELECT to_jsonb(a) - 'private_key' AS account_attributes, to_jsonb(stats) AS stat_attributes
      FROM accounts a JOIN account_stats stats ON stats.account_id = a.id
      WHERE a.discoverable AND a.silenced_at IS NULL AND a.suspended_at IS NULL
        AND a.requested_deletion_at IS NULL AND a.moved_to_account_id IS NULL
        AND (a.domain IS NOT NULL OR EXISTS (
          SELECT 1 FROM users u WHERE u.account_id = a.id AND u.approved AND u.confirmed_at IS NOT NULL
        ))
        /*local*/ /*excluded_accounts*/ /*excluded_domains*/
      /*order*/ LIMIT :limit OFFSET :offset
    SQL
    DirectoryPage.optional(:local, 'AND a.domain IS NULL')
      .optional(:excluded_accounts, 'AND a.id <> ALL(:excluded_account_ids::bigint[])')
      .optional(:excluded_domains, 'AND (a.domain IS NULL OR a.domain <> ALL(:excluded_domains::varchar[]))')
      .optional(:new, order: 'ORDER BY a.id DESC')
      .optional(:active, order: 'ORDER BY stats.last_status_at DESC NULLS LAST, a.id DESC')

    RssStatuses = many(<<~SQL)
      SELECT s.* FROM statuses s
      WHERE s.account_id = :account_id AND s.deleted_at IS NULL
        AND s.visibility IN (0, 1) AND s.reblog_of_id IS NULL
        /*without_replies*/ /*only_media*/ /*tagged*/
      ORDER BY s.id DESC LIMIT :limit
    SQL
    RssStatuses
      .optional(:without_replies, 'AND (NOT s.reply OR s.in_reply_to_account_id = s.account_id)')
      .optional(:only_media, 'AND EXISTS (SELECT 1 FROM media_attachments m WHERE m.status_id = s.id AND m.account_id = s.account_id)')
      .optional(:tagged, 'AND EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = :tag_id)')

    fragment :account_status_filter, <<~SQL.squish
      FROM statuses s
      WHERE s.account_id = :account_id
        /*kept*/ /*visibilities*/
        /*visibility_public_or_private_mentioned*/ /*visibility_list_or_mentioned*/
        /*visibility_distributable_or_mentioned*/ /*visibility_mentioned*/
        /*reblog_filter*/ /*pinned*/ /*media*/ /*no_replies*/ /*no_reblogs*/ /*tagged*/
    SQL

    AccountStatuses = many(<<~SQL)
      SELECT s.* {account_status_filter}
        /*before*/ /*after*/
      ORDER BY /*pin_order*/ s.id /*direction*/ /*limit*/
    SQL
    AccountStatuses.optional(:ascending, direction: 'ASC')
      .optional(:descending, direction: 'DESC')
      .optional(:pin_order, '(SELECT p.created_at FROM status_pins p WHERE p.account_id = :account_id AND p.status_id = s.id) DESC,')
      .optional(:before, 'AND s.id < :before_id')
      .optional(:after, 'AND s.id > :after_id')
      .optional(:limit, 'LIMIT :limit')
    ReportableAccountStatusIds = column <<~SQL
      SELECT s.id {account_status_filter} AND s.id = ANY(:ids::bigint[])
      ORDER BY s.id DESC
    SQL
    [AccountStatuses, ReportableAccountStatusIds].each do |query|
      query.optional(:kept, 'AND s.deleted_at IS NULL')
        .optional(:visibilities, 'AND s.visibility = ANY(:visibilities::int[])')
        .optional(:visibility_public_or_private_mentioned, 'AND (s.visibility IN (0,1) OR (s.visibility = 2 AND EXISTS (SELECT 1 FROM mentions m WHERE m.status_id = s.id AND m.account_id = :viewer_id )))')
        .optional(:visibility_list_or_mentioned, 'AND (s.visibility IN (0,1,2) OR EXISTS (SELECT 1 FROM mentions m WHERE m.status_id = s.id AND m.account_id = :viewer_id))')
        .optional(:visibility_distributable_or_mentioned, 'AND (s.visibility IN (0,1) OR EXISTS (SELECT 1 FROM mentions m WHERE m.status_id = s.id AND m.account_id = :viewer_id))')
        .optional(:visibility_mentioned, 'AND EXISTS (SELECT 1 FROM mentions m WHERE m.status_id = s.id AND m.account_id = :viewer_id)')
        .optional(:reblog_filter, 'AND (s.reblog_of_id IS NULL OR EXISTS (SELECT 1 FROM statuses rs JOIN accounts ra ON ra.id = rs.account_id WHERE rs.id = s.reblog_of_id AND (ra.domain IS NULL OR NOT (ra.domain = ANY(:excluded_domains::text[]))) AND NOT (ra.id = ANY(:excluded_account_ids::bigint[]))))')
        .optional(:pinned, 'AND EXISTS (SELECT 1 FROM status_pins p WHERE p.account_id = :account_id AND p.status_id = s.id)')
        .optional(:media, 'AND (s.ordered_media_attachment_ids IS NULL OR s.ordered_media_attachment_ids <> \'{}\'::bigint[]) AND EXISTS (SELECT 1 FROM media_attachments ma WHERE ma.status_id = s.id AND ma.account_id = :account_id)')
        .optional(:no_replies, 'AND (s.reply = FALSE OR s.in_reply_to_account_id = s.account_id)')
        .optional(:no_reblogs, 'AND s.reblog_of_id IS NULL')
        .optional(:tagged, 'AND EXISTS (SELECT 1 FROM statuses_tags st WHERE st.status_id = s.id AND st.tag_id = :tag_id)')
    end
  end
end
