# frozen_string_literal: true

class GroupedNotificationPage
  module Queries
    extend Qsql::Queries

    # Seek to the next unseen group using the account/id
    # index. Deduplication is within this request's cursor bounds, not global.
    # Filtering and optional grouping use the stored type, before decoding legacy rows.
    Page = many(<<~SQL)
      WITH RECURSIVE eligible AS NOT MATERIALIZED (
        SELECT n.id, n.account_id, n.created_at, n.updated_at, n.filtered, n.from_account_id,
               n.activity_id, n.activity_type, n.type, n.group_key,
               COALESCE(/*group_type_start*/ n.group_key /*group_type_end*/, 'ungrouped-' || n.id) AS page_group_key
        FROM notifications n
        JOIN accounts a ON a.id = n.from_account_id
        WHERE n.account_id = :viewer_id AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
          /*unfiltered*/ /*filter_types*/ /*before*/ /*after*/
      ), page AS (
        (SELECT n.*, ARRAY[n.page_group_key] AS visited FROM eligible n ORDER BY n.id /*direction*/ LIMIT 1)
        UNION ALL
        SELECT next_notification.*, array_append(p.visited, next_notification.page_group_key)
        FROM page p
        CROSS JOIN LATERAL (
          SELECT n.* FROM eligible n
          WHERE n.page_group_key <> ALL(p.visited) /*seek*/
          ORDER BY n.id /*direction*/ LIMIT 1
        ) next_notification
        WHERE cardinality(p.visited) < :limit::integer
      ), typed AS (
        SELECT id, account_id, created_at, updated_at, filtered, from_account_id, activity_id, activity_type, group_key, type AS raw_type,
               COALESCE(type, CASE activity_type
                 WHEN 'Mention' THEN 'mention'
                 WHEN 'Status' THEN 'reblog'
                 WHEN 'Follow' THEN 'follow'
                 WHEN 'FollowRequest' THEN 'follow_request'
                 WHEN 'Favourite' THEN 'favourite'
                 WHEN 'Poll' THEN 'poll'
                 WHEN 'Quote' THEN 'quote'
               END) AS type
        FROM page
      )
      SELECT p.*, CASE p.type
               WHEN 'reblog' THEN reblog.reblog_of_id
               WHEN 'mention' THEN m.status_id
               WHEN 'favourite' THEN f.status_id
               WHEN 'poll' THEN poll.status_id
               WHEN 'quote' THEN q.status_id
               WHEN 'status' THEN p.activity_id
               WHEN 'update' THEN p.activity_id
               WHEN 'quoted_update' THEN p.activity_id
             END AS status_id
      FROM typed p
      LEFT JOIN statuses reblog ON p.type = 'reblog' AND reblog.id = p.activity_id AND reblog.deleted_at IS NULL
      LEFT JOIN mentions m ON p.type = 'mention' AND m.id = p.activity_id
      LEFT JOIN favourites f ON p.type = 'favourite' AND f.id = p.activity_id
      LEFT JOIN polls poll ON p.type = 'poll' AND poll.id = p.activity_id
      LEFT JOIN quotes q ON p.type = 'quote' AND q.id = p.activity_id
      ORDER BY p.id DESC
      LIMIT :limit
    SQL
    Page.optional(:descending, direction: 'DESC', seek: 'AND n.id < p.id')
    Page.optional(:ascending, direction: 'ASC', seek: 'AND n.id > p.id')
    Page.optional(:unfiltered, 'AND NOT n.filtered')
    Page.optional(:filter_types, 'AND n.type = ANY(:types::varchar[])')
    Page.optional(:group_types, group_type_start: 'CASE WHEN n.type = ANY(:grouped_types::varchar[]) THEN', group_type_end: 'END')
    Page.optional(:before, 'AND n.id < :before_id')
    Page.optional(:after, 'AND n.id > :after_id')

    # Stock metadata uses the historical group (including filtered/suspended
    # senders), and applies the page's upper bound but not its lower bound to
    # count/sample. Preserve repeated senders in sample_account_ids.
    GroupDetails = many(<<~SQL).index_by(:group_key).skip_if_empty(:group_keys)
      SELECT groups.group_key, latest.id AS latest_id, latest.created_at AS latest_at,
             ARRAY(SELECT n.from_account_id FROM notifications n
                   WHERE n.account_id = :viewer_id AND n.group_key = groups.group_key /*upper*/
                   ORDER BY n.id DESC LIMIT :sample_size) AS sample_account_ids,
             (SELECT count(*) FROM notifications n
              WHERE n.account_id = :viewer_id AND n.group_key = groups.group_key /*upper*/) AS notifications_count,
             (SELECT n.id FROM notifications n
              WHERE n.account_id = :viewer_id AND n.group_key = groups.group_key AND n.id >= :lower_id
              ORDER BY n.id ASC LIMIT 1) AS min_id
      FROM unnest(:group_keys::text[]) AS groups(group_key)
      LEFT JOIN LATERAL (
        SELECT n.id, n.created_at FROM notifications n
        WHERE n.account_id = :viewer_id AND n.group_key = groups.group_key /*upper*/
        ORDER BY n.id DESC LIMIT 1
      ) latest ON TRUE
    SQL
    GroupDetails.optional(:inclusive, upper: 'AND n.id <= :upper_id')
    GroupDetails.optional(:exclusive, upper: 'AND n.id < :upper_id')

    # This endpoint pages occurrences, not distinct senders. It includes
    # filtered notifications but excludes currently unavailable senders.
    AccountOccurrences = many <<~SQL
      SELECT n.id, n.from_account_id
      FROM notifications n
      JOIN accounts sender ON sender.id = n.from_account_id
      WHERE n.account_id = :viewer_id AND n.group_key = :group_key
        AND sender.suspended_at IS NULL AND sender.requested_deletion_at IS NULL
        /*before*/ /*after*/
      ORDER BY n.id DESC
      LIMIT :limit
    SQL
    AccountOccurrences.optional(:before, 'AND n.id < :before_id')
    AccountOccurrences.optional(:after, 'AND n.id > :after_id')

    # Poll options and owner IDs are the page snapshot. Domains and the
    # current viewer's own votes are sampled on the rendering connection.
    RenderPolls = many(<<~SQL).index_by(:poll_id)
      SELECT page.poll_id, owner.domain,
             ARRAY(SELECT choice FROM poll_votes
                   WHERE poll_id = page.poll_id AND account_id = :viewer_id LIMIT 2) AS choices
      FROM unnest(:poll_ids::bigint[], :owner_ids::bigint[]) AS page(poll_id, owner_id)
      LEFT JOIN accounts owner ON owner.id = page.owner_id
    SQL

    Reports = many(<<~SQL).index_by(:id).skip_if_empty(:ids)
      SELECT r.id, r.target_account_id, r.action_taken_at, r.category, r.comment,
             r.forwarded, r.created_at, r.status_ids, r.rule_ids,
             ARRAY(SELECT c.id FROM collections c JOIN collection_reports cr ON cr.collection_id = c.id
                   WHERE cr.report_id = r.id) AS collection_ids
      FROM reports r WHERE r.id = ANY(:ids)
    SQL
  end
end
