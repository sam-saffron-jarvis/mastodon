# frozen_string_literal: true

module Announcements
  module Queries
    extend Qsql::Queries

    COLUMNS = 'id, all_day, ends_at, notification_sent_at, published, published_at, scheduled_at, starts_at, status_ids, text, created_at, updated_at'
    CHRONOLOGY = 'COALESCE(starts_at, scheduled_at, published_at, created_at)'

    Find = one "SELECT #{COLUMNS} FROM announcements WHERE id = :id LIMIT 1"
    FindPublished = one "SELECT #{COLUMNS} FROM announcements WHERE id = :id AND published"
    Exists = value 'SELECT EXISTS (SELECT 1 FROM announcements WHERE id = :id) AS present'
    AnyPublished = value 'SELECT EXISTS (SELECT 1 FROM announcements WHERE published) AS present'
    Count = value 'SELECT COUNT(*) FROM announcements'

    Published = many "SELECT #{COLUMNS} FROM announcements WHERE published ORDER BY #{CHRONOLOGY}"
    MutedIds = column <<~SQL
      SELECT announcement_id FROM announcement_mutes
      WHERE account_id = :account_id AND announcement_id = ANY(:announcement_ids::bigint[])
    SQL

    # The stock me flag is per name, even when historic reactions with the same
    # name belong to different custom-emoji groups.
    PageReactions = many(<<~SQL).group_by(:announcement_id)
      SELECT announcement_id, name, custom_emoji_id, COUNT(*) AS count,
             bool_or(bool_or(account_id = :account_id)) OVER (PARTITION BY announcement_id, name) AS me
      FROM announcement_reactions
      WHERE announcement_id = ANY(:announcement_ids::bigint[])
      GROUP BY announcement_id, name, custom_emoji_id
      ORDER BY announcement_id, MIN(created_at) ASC
    SQL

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

    # Live-stream broadcasts use recent sign-in, unlike email distribution.
    BroadcastAccounts = many <<~SQL
      SELECT u.id AS user_id, u.account_id
      FROM users u JOIN accounts a ON a.id = u.account_id
      WHERE u.current_sign_in_at >= :cutoff AND (:after_id::bigint IS NULL OR u.id > :after_id)
      ORDER BY u.id LIMIT :limit
    SQL

    Insert = one <<~SQL
      INSERT INTO announcements (all_day, ends_at, notification_sent_at, published, published_at, scheduled_at, starts_at, status_ids, text, created_at, updated_at)
      VALUES (:all_day, :ends_at, :notification_sent_at, :published, :published_at, :scheduled_at, :starts_at, CAST(:status_ids AS bigint[]), :text, :created_at, :updated_at)
      RETURNING #{COLUMNS}
    SQL

    Edit = one <<~SQL
      UPDATE announcements
      SET all_day = CASE WHEN 'all_day' = ANY(:changed::text[]) THEN :all_day::boolean ELSE all_day END,
          ends_at = CASE WHEN 'ends_at' = ANY(:changed::text[]) THEN :ends_at::timestamp ELSE ends_at END,
          starts_at = CASE WHEN 'starts_at' = ANY(:changed::text[]) THEN :starts_at::timestamp ELSE starts_at END,
          scheduled_at = CASE WHEN NOT published AND 'scheduled_at' = ANY(:changed::text[]) THEN :scheduled_at::timestamp ELSE scheduled_at END,
          text = CASE WHEN 'text' = ANY(:changed::text[]) THEN :text::text ELSE text END,
          updated_at = :now
      WHERE id = :id RETURNING #{COLUMNS}
    SQL

    Publish = one <<~SQL
      UPDATE announcements SET published = TRUE, published_at = :now, scheduled_at = NULL, updated_at = :now
      WHERE id = :id RETURNING #{COLUMNS}
    SQL

    Unpublish = one <<~SQL
      UPDATE announcements SET published = FALSE, scheduled_at = NULL, updated_at = :now
      WHERE id = :id RETURNING #{COLUMNS}
    SQL

    # Fetching links may involve remote services. Only attach them to the text
    # we actually parsed. A cancelled or postponed job must not publish a draft.
    PrepareBroadcast = one <<~SQL
      UPDATE announcements SET status_ids = :status_ids::bigint[], updated_at = :now,
        published_at = CASE WHEN published THEN published_at ELSE :now END,
        scheduled_at = CASE WHEN published THEN scheduled_at ELSE NULL END, published = TRUE
      WHERE id = :id AND text = :text AND (published OR scheduled_at <= :now)
        AND (ends_at IS NULL OR ends_at > :now)
      RETURNING #{COLUMNS}
    SQL

    Delete = exec 'DELETE FROM announcements WHERE id = :id'
  end
end
