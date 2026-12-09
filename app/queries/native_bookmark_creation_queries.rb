# frozen_string_literal: true

module NativeBookmarkCreationQueries
  extend Qsql::Queries

  # Don't infer the absence of a stored association from a post's text or
  # the POST parameters. A missing Everyone role also stays on stock, where
  # the serializer can create it on first use.
  fragment :simple_render_graph, <<~SQL
    NOT EXISTS (SELECT 1 FROM media_attachments WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM mentions WHERE status_id = s.id AND NOT silent)
      AND NOT EXISTS (SELECT 1 FROM statuses_tags WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM tagged_objects WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM preview_cards_statuses WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM quotes WHERE status_id = s.id)
      AND NOT EXISTS (
        SELECT 1 FROM users u LEFT JOIN user_roles r ON r.id = COALESCE(u.role_id, -99)
        WHERE u.account_id = s.account_id AND r.id IS NULL
      )
  SQL

  # Select the kept Status.find snapshot without loading policy inputs. A NULL
  # graph means an existing status outside the standalone path, not a miss.
  Root = one <<~SQL
    SELECT s.*, CASE
      WHEN s.visibility = 0 AND (s.local OR s.uri IS NULL) AND s.reblog_of_id IS NULL
        AND s.in_reply_to_id IS NULL AND s.in_reply_to_account_id IS NULL AND NOT s.reply
        AND a.domain IS NULL AND a.id <> -99
      THEN ({simple_render_graph})
    END AS simple_render_graph
    FROM statuses s LEFT JOIN accounts a ON a.id = s.account_id
    WHERE s.id = :id AND s.deleted_at IS NULL
  SQL

  ShowAuthor = one <<~SQL
    SELECT to_jsonb(a) - 'private_key' || jsonb_build_object('also_known_as', a.also_known_as::text,
        'attribution_domains', a.attribution_domains::text) AS attributes
    FROM accounts a WHERE a.id = :id
  SQL

  ShowBlocked = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM blocks WHERE account_id = :author_id AND target_account_id = :viewer_id)
  SQL

  # Read the serializer's live associations after the write, rechecking the
  # shape before installing any empty targets on the authorized Status.
  RenderInputs = one <<~SQL
    SELECT to_jsonb(st) AS status_stat, to_jsonb(ast) AS account_stat,
           row_to_json(author_user) AS author_user, to_jsonb(role) AS author_role,
           to_jsonb(c) AS conversation,
           CASE WHEN app.id IS NOT NULL THEN json_build_object('id', app.id, 'name', app.name, 'website', app.website) END AS application,
           EXISTS (SELECT 1 FROM follows WHERE account_id = :viewer_id AND target_account_id = s.account_id) AS viewer_follows_author,
           EXISTS (SELECT 1 FROM follows WHERE account_id = s.account_id AND target_account_id = :viewer_id) AS author_follows_viewer
    FROM (SELECT :id::bigint AS id, :author_id::bigint AS account_id) s
    LEFT JOIN status_stats st ON st.status_id = s.id
    LEFT JOIN account_stats ast ON ast.account_id = s.account_id
    LEFT JOIN LATERAL (
      SELECT id, account_id, role_id, settings FROM users WHERE account_id = s.account_id LIMIT 1
    ) author_user ON TRUE
    LEFT JOIN user_roles role ON author_user.id IS NOT NULL AND role.id = COALESCE(author_user.role_id, -99)
    LEFT JOIN conversations c ON c.id = :conversation_id
    LEFT JOIN oauth_applications app ON app.id = :application_id
    WHERE {simple_render_graph}
  SQL
end
