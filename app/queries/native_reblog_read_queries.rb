# frozen_string_literal: true

module NativeReblogReadQueries
  extend Qsql::Queries

  # This is the requested row, never the canonical row behind a wrapper. The
  # absence checks only admit the read; they do not preload any associations
  # for persistence, effects or rendering.
  Target = one <<~SQL.squish
    SELECT s.*
    FROM statuses s JOIN accounts a ON a.id = s.account_id
    WHERE s.id = :id AND s.deleted_at IS NULL AND a.domain IS NULL AND (s.local OR s.uri IS NULL)
      AND s.visibility = :visibility AND s.reblog_of_id IS NULL
      AND NOT s.reply AND s.in_reply_to_id IS NULL AND s.in_reply_to_account_id IS NULL
      AND NOT s.sensitive AND s.spoiler_text = '' AND s.poll_id IS NULL
      AND (s.ordered_media_attachment_ids IS NULL OR s.ordered_media_attachment_ids = ARRAY[]::bigint[])
      AND NOT EXISTS (SELECT 1 FROM media_attachments WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM polls WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM mentions WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM statuses_tags WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM tagged_objects WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM preview_cards_statuses WHERE status_id = s.id)
      AND NOT EXISTS (SELECT 1 FROM quotes WHERE status_id = s.id)
  SQL

  # Keep the kept scope's descending order and do not look up the original
  # at the same time: the original read follows ownership authorization.
  OwnedBoost = one 'SELECT * FROM statuses WHERE account_id = :account_id AND reblog_of_id = :reblog_of_id AND deleted_at IS NULL ORDER BY id DESC LIMIT 1'

  Author = one <<~SQL.squish
    SELECT to_jsonb(a) - 'private_key' || jsonb_build_object('also_known_as', a.also_known_as::text,
        'attribution_domains', a.attribution_domains::text) AS attributes
    FROM accounts a WHERE a.id = :id AND a.domain IS NULL
  SQL

  Blocked = value <<~SQL.squish
    SELECT EXISTS (SELECT 1 FROM blocks WHERE account_id = :account_id AND target_account_id = :target_account_id)
  SQL
end
