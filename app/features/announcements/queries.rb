# frozen_string_literal: true

module Announcements::Queries
  extend Qsql::Queries

  COLUMNS = 'id, all_day, ends_at, notification_sent_at, published, published_at, scheduled_at, starts_at, status_ids, text, created_at, updated_at'
  CHRONOLOGY = 'COALESCE(starts_at, scheduled_at, published_at, created_at)'

  Find = one "SELECT #{COLUMNS} FROM announcements WHERE id = :id LIMIT 1"
  FindPublished = one "SELECT #{COLUMNS} FROM announcements WHERE id = :id AND published"
  Exists = value 'SELECT EXISTS (SELECT 1 FROM announcements WHERE id = :id) AS present'
  AnyPublished = value 'SELECT EXISTS (SELECT 1 FROM announcements WHERE published) AS present'
  Count = value 'SELECT COUNT(*) FROM announcements'

  Published = many "SELECT #{COLUMNS} FROM announcements WHERE published ORDER BY #{CHRONOLOGY}"
  Unpublished = many "SELECT #{COLUMNS} FROM announcements WHERE NOT published ORDER BY #{CHRONOLOGY}"
  Chronological = many "SELECT #{COLUMNS} FROM announcements ORDER BY #{CHRONOLOGY}"
  ReverseChronological = many "SELECT #{COLUMNS} FROM announcements ORDER BY #{CHRONOLOGY} DESC"

  AdminTotals = one <<~SQL
    SELECT COUNT(*) AS total, COUNT(*) FILTER (WHERE published) AS live FROM announcements
  SQL
  AdminPage = many <<~SQL
    SELECT #{COLUMNS} FROM announcements WHERE TRUE /*published*/ /*unpublished*/
    ORDER BY #{CHRONOLOGY} DESC, id DESC LIMIT :limit OFFSET :offset
  SQL
  AdminPage.optional(:published, 'AND published').optional(:unpublished, 'AND NOT published')

  Scheduled = many <<~SQL
    SELECT id, scheduled_at FROM announcements
    WHERE NOT published AND scheduled_at <= :through ORDER BY scheduled_at, id
  SQL

  Expire = exec <<~SQL
    UPDATE announcements SET published = FALSE, scheduled_at = NULL, updated_at = :now
    WHERE published AND ends_at <= :now
  SQL

  ClaimDistribution = value <<~SQL
    UPDATE announcements SET notification_sent_at = :now, updated_at = :now
    WHERE id = :id AND published AND notification_sent_at IS NULL RETURNING id
  SQL

  fragment :recipients, <<~SQL
    FROM users u JOIN accounts a ON a.id = u.account_id
    WHERE u.confirmed_at IS NOT NULL AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
  SQL
  RecipientCount = value 'SELECT COUNT(*) {recipients}'
  RecipientBatch = column 'SELECT u.id {recipients} AND u.id > :after_id ORDER BY u.id LIMIT :limit'

  Insert = one <<~SQL
    INSERT INTO announcements (all_day, ends_at, notification_sent_at, published, published_at, scheduled_at, starts_at, status_ids, text, created_at, updated_at)
    VALUES (:all_day, :ends_at, :notification_sent_at, :published, :published_at, :scheduled_at, :starts_at, CAST(:status_ids AS bigint[]), :text, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE announcements SET all_day = :all_day, ends_at = :ends_at, notification_sent_at = :notification_sent_at,
      published = :published, published_at = :published_at, scheduled_at = :scheduled_at, starts_at = :starts_at,
      status_ids = CAST(:status_ids AS bigint[]), text = :text, updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM announcements WHERE id = :id'
end
