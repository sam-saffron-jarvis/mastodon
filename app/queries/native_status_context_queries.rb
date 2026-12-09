# frozen_string_literal: true

module NativeStatusContextQueries
  extend Qsql::Queries

  fragment :follows, <<~SQL
    EXISTS (SELECT 1 FROM follows WHERE account_id = :viewer_id AND target_account_id = s.account_id)
  SQL

  fragment :mentioned, <<~SQL
    EXISTS (SELECT 1 FROM mentions WHERE status_id = s.id AND account_id = :viewer_id)
  SQL

  # Same as StatusPolicy#show?, including silent mentions and the instance actor.
  fragment :can_show, <<~SQL
    (a.id = -99 OR (a.suspended_at IS NULL AND a.requested_deletion_at IS NULL)) AND
    CASE
      WHEN :viewer_id::bigint IS NULL THEN s.visibility NOT IN (2, 3, 4)
      WHEN s.visibility IN (3, 4) THEN s.account_id = :viewer_id OR {mentioned}
      WHEN s.visibility = 2 THEN s.account_id = :viewer_id OR {follows} OR {mentioned}
      ELSE NOT EXISTS (SELECT 1 FROM blocks WHERE account_id = s.account_id AND target_account_id = :viewer_id)
        AND NOT EXISTS (SELECT 1 FROM account_domain_blocks WHERE account_id = s.account_id AND domain = :viewer_domain::varchar)
    END
  SQL

  Root = one <<~SQL
    SELECT s.id, s.in_reply_to_id, s.created_at, s.fetched_replies_at,
           (s.local OR s.uri IS NULL) AS local, s.visibility, ({can_show}) AS allowed
    FROM statuses s JOIN accounts a ON a.id = s.account_id
    WHERE s.id = :id AND s.deleted_at IS NULL
  SQL

  RootStatus = one <<~SQL
    SELECT s.*, ({can_show}) AS allowed
    FROM statuses s JOIN accounts a ON a.id = s.account_id
    WHERE s.id = :id AND s.deleted_at IS NULL
  SQL

  # Traverse all rows, including discarded or invisible intermediates. Stock
  # applies path ordering and the limit BEFORE loading/filtering kept statuses.
  Ancestors = column <<~SQL
    WITH RECURSIVE tree(id, in_reply_to_id, path) AS (
      SELECT id, in_reply_to_id, ARRAY[id] FROM statuses WHERE id = :parent_id
      UNION ALL
      SELECT s.id, s.in_reply_to_id, tree.path || s.id
      FROM tree JOIN statuses s ON s.id = tree.in_reply_to_id
      WHERE s.id <> ALL(tree.path)
    )
    SELECT id FROM tree ORDER BY path LIMIT :limit
  SQL

  Descendants = column <<~SQL
    WITH RECURSIVE tree(id, path) AS (
      SELECT id, ARRAY[id] FROM statuses WHERE id = :id
      UNION ALL
      SELECT s.id, tree.path || s.id
      FROM tree JOIN statuses s ON s.in_reply_to_id = tree.id
      WHERE (:depth::integer IS NULL OR cardinality(tree.path) < :depth) AND s.id <> ALL(tree.path)
    )
    SELECT id FROM tree ORDER BY path LIMIT :limit
  SQL

  fragment :visible_member, <<~SQL
    ((:viewer_id::bigint IS NOT NULL AND s.account_id = :viewer_id) OR
      (({can_show})
        AND (a.silenced_at IS NULL OR {follows})
        AND NOT EXISTS (SELECT 1 FROM blocks WHERE account_id = :viewer_id AND target_account_id = s.account_id)
        AND NOT EXISTS (SELECT 1 FROM account_domain_blocks WHERE account_id = :viewer_id AND domain = a.domain)
        AND NOT EXISTS (SELECT 1 FROM mutes WHERE account_id = :viewer_id AND target_account_id = s.account_id)
      ))
  SQL

  fragment :kept_members, <<~SQL
    FROM statuses s JOIN accounts a ON a.id = s.account_id
    WHERE s.id = ANY(:ids) AND s.deleted_at IS NULL
  SQL

  Members = many(<<~SQL).index_by(:id).skip_if_empty(:ids)
    SELECT s.id, s.account_id, s.in_reply_to_account_id, ({visible_member}) AS allowed
    {kept_members}
  SQL

  MemberStatuses = many(<<~SQL).index_by(:id).skip_if_empty(:ids)
    SELECT s.*, a.domain AS account_domain, ({visible_member}) AS allowed
    {kept_members}
  SQL
end
