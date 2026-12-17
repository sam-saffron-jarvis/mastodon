# frozen_string_literal: true

module NativeTimelineAttachmentQueries
  extend Qsql::Queries

  Media = many(<<~SQL).group_by(:status_id).skip_if_empty(:status_ids)
    SELECT m.id, m.status_id, m.type, m.processing, m.remote_url, m.shortcode,
           m.file_file_name, m.file_content_type, m.file_storage_schema_version, m.file_meta,
           m.thumbnail_file_name, m.thumbnail_remote_url, m.thumbnail_storage_schema_version,
           m.description, m.blurhash,
           (s.id IS NULL OR s.deleted_at IS NOT NULL OR
             (owner.suspended_at IS NOT NULL AND owner.id <> -99)) AS on_hold
    FROM media_attachments m
    LEFT JOIN statuses s ON s.id = m.status_id
    LEFT JOIN accounts owner ON owner.id = m.account_id
    WHERE m.status_id = ANY(:status_ids)
  SQL

  Cards = many(<<~SQL).index_by(:status_id).skip_if_empty(:status_ids)
    SELECT DISTINCT ON (pcs.status_id)
           pcs.status_id, pcs.url AS original_url,
           c.id, c.url, c.title, c.description, c.language, c.type, c.author_name, c.author_url,
           c.provider_name, c.provider_url, c.html, c.width, c.height,
           c.image_file_name, c.image_content_type, c.image_storage_schema_version, c.image_description,
           c.embed_url, c.blurhash, c.published_at, c.author_account_id, c.unverified_author_account_id
    FROM preview_cards_statuses pcs
    JOIN preview_cards c ON c.id = pcs.preview_card_id
    WHERE pcs.status_id = ANY(:status_ids)
    ORDER BY pcs.status_id, pcs.preview_card_id
  SQL

  Polls = many(<<~SQL).index_by(:id).skip_if_empty(:poll_ids)
    SELECT p.id, p.account_id, a.domain, p.expires_at, p.multiple, p.votes_count, p.voters_count,
           p.options, p.cached_tallies, p.hide_totals
    FROM polls p
    LEFT JOIN accounts a ON a.id = p.account_id
    WHERE p.id = ANY(:poll_ids)
  SQL

  PollVotes = many(<<~SQL).group_by(:poll_id).skip_if_empty(:poll_ids)
    SELECT poll_id, choice
    FROM poll_votes
    WHERE account_id = :viewer_id AND poll_id = ANY(:poll_ids)
  SQL
end
