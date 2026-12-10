# frozen_string_literal: true

module NativeAnnouncementQueries
  extend Qsql::Queries

  # The stock projection and chronology, including the absence of a tiebreaker.
  DirectPublished = many(<<~SQL)
    SELECT "announcements".* FROM "announcements"
    WHERE "announcements"."published" = :published
    ORDER BY COALESCE(announcements.starts_at, announcements.scheduled_at, announcements.published_at, announcements.created_at) ASC
  SQL

  PublishedRecords = Qsql::Rails.hydrate(DirectPublished, 'Announcement')

  Published = many(<<~SQL)
    SELECT to_jsonb(a) || jsonb_build_object('status_ids', a.status_ids::text) AS attributes,
           cardinality(a.status_ids) > 0 AS has_statuses,
           COALESCE(a.starts_at, a.scheduled_at, a.published_at, a.created_at) AS chronology
    FROM announcements a
    WHERE a.published
    ORDER BY chronology
  SQL

  Muted = column(<<~SQL)
    SELECT m.announcement_id
    FROM announcement_mutes m JOIN announcements a ON a.id = m.announcement_id
    WHERE a.published AND m.account_id = :account_id
  SQL

  Reactions = many(<<~SQL)
    SELECT r.announcement_id, r.name, r.custom_emoji_id, COUNT(*) AS count,
           BOOL_OR(r.account_id = :account_id) AS me, MIN(r.created_at) AS chronology
    FROM announcement_reactions r JOIN announcements a ON a.id = r.announcement_id
    WHERE a.published
    GROUP BY r.announcement_id, r.name, r.custom_emoji_id
    ORDER BY r.announcement_id, chronology
  SQL
end
