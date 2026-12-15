# frozen_string_literal: true

# Every markers statement in the application. The Marker ActiveRecord model is
# retired; this module is the only remaining SQL surface for the table.
module NativeMarkerQueries
  extend Qsql::Queries

  # The retired model's `find_or_create_by(timeline:)` lookup shape: first row
  # for the owner and timeline, with no explicit order.
  Owned = one <<~SQL.squish
    SELECT id, last_read_id, lock_version, updated_at
    FROM markers
    WHERE user_id = :user_id AND timeline = :timeline
    LIMIT 1
  SQL

  # Stock retries the lookup under a row lock when another writer wins the
  # unique index inside its transaction (create_or_find_by's rescue path).
  LockedOwned = one <<~SQL
    SELECT id, last_read_id, lock_version, updated_at
    FROM markers
    WHERE user_id = :user_id AND timeline = :timeline
    LIMIT 1
    FOR UPDATE
  SQL

  # Stock created the row with only the association and timestamps, letting the
  # column defaults supply last_read_id and lock_version.
  Insert = one <<~SQL.squish
    INSERT INTO markers (user_id, timeline, created_at, updated_at)
    VALUES (:user_id, :timeline, :now, :now)
    RETURNING id, last_read_id, lock_version, updated_at
  SQL

  # Stock's versioned update: one lock_version bump and one timestamp per
  # changed row. Zero rows means another writer won the optimistic race.
  Update = one <<~SQL.squish
    UPDATE markers
    SET last_read_id = :last_read_id, lock_version = lock_version + 1, updated_at = :now
    WHERE id = :id AND user_id = :user_id AND lock_version = :lock_version
    RETURNING lock_version
  SQL

  Index = many <<~SQL.squish
    SELECT id, timeline, last_read_id, lock_version, updated_at
    FROM markers
    WHERE user_id = :user_id AND timeline = ANY(:timelines::varchar[])
  SQL

  Notification = value <<~SQL.squish
    SELECT last_read_id
    FROM markers
    WHERE user_id = :user_id AND timeline = 'notifications'
    LIMIT 1
  SQL
end
