# frozen_string_literal: true

module AnnouncementQueries
  extend Qsql::Queries

  COLUMNS = 'id, all_day, ends_at, notification_sent_at, published, published_at, scheduled_at, starts_at, status_ids, text, created_at, updated_at'
  CHRONOLOGY = 'COALESCE(starts_at, scheduled_at, published_at, created_at)'

  Find = one "SELECT #{COLUMNS} FROM announcements WHERE id = :id LIMIT 1"
  ByIds = many "SELECT #{COLUMNS} FROM announcements WHERE id = ANY(:ids::bigint[]) ORDER BY id ASC"
  Count = value 'SELECT COUNT(*) FROM announcements'

  Collection = many <<~SQL
    SELECT #{COLUMNS} FROM announcements
    WHERE TRUE /*id*/ /*published*/ /*unpublished*/ /*scheduled_at_lte*/ /*ends_at_lte*/
    /*order_chronological_asc*/ /*order_chronological_desc*/
  SQL
  Exists = value <<~SQL
    SELECT EXISTS (
      SELECT 1 FROM announcements
      WHERE TRUE /*id*/ /*published*/ /*unpublished*/ /*scheduled_at_lte*/ /*ends_at_lte*/
    ) AS present
  SQL
  [Collection, Exists].each do |query|
    query.optional(:id, 'AND id = :id')
      .optional(:published, 'AND published = TRUE')
      .optional(:unpublished, 'AND published = FALSE')
      .optional(:scheduled_at_lte, 'AND scheduled_at IS NOT NULL AND scheduled_at <= :time')
      .optional(:ends_at_lte, 'AND ends_at IS NOT NULL AND ends_at <= :time')
  end
  Collection.optional(:order_chronological_asc, "ORDER BY #{CHRONOLOGY} ASC")
    .optional(:order_chronological_desc, "ORDER BY #{CHRONOLOGY} DESC")

  MarkNotified = one <<~SQL
    UPDATE announcements SET notification_sent_at = :now, updated_at = :now
    WHERE id = :id RETURNING notification_sent_at, updated_at
  SQL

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
