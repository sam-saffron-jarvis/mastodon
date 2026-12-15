# frozen_string_literal: true

# Every mutes statement in the application. The Mute ActiveRecord model is
# retired; this module is the only remaining SQL surface for the table.
module MuteQueries
  extend Qsql::Queries

  fragment :columns, 'id, account_id, target_account_id, hide_notifications, expires_at, created_at, updated_at'

  # The retired model's `find_by(target_account:)` lookup: one row per owner and
  # target, guaranteed by the unique index.
  Find = one <<~SQL.squish
    SELECT {columns} FROM mutes
    WHERE account_id = :account_id AND target_account_id = :target_account_id
    LIMIT 1
  SQL

  ById = one 'SELECT {columns} FROM mutes WHERE id = :id'
  ExpiredForUpdate = one 'SELECT {columns} FROM mutes WHERE id = :id AND expires_at < :cutoff FOR UPDATE'

  ByOwner = many 'SELECT {columns} FROM mutes WHERE account_id = :account_id ORDER BY id ASC'
  ByTarget = many 'SELECT {columns} FROM mutes WHERE target_account_id = :target_account_id ORDER BY id ASC'

  # Match the two unscoped dependent association loads, not the ordered merge
  # readers above. Stock destroys each direction in the order it was loaded.
  DependentByOwner = many 'SELECT {columns} FROM mutes WHERE account_id = :account_id'
  DependentByTarget = many 'SELECT {columns} FROM mutes WHERE target_account_id = :target_account_id'

  Muting = value <<~SQL.squish
    SELECT EXISTS (
      SELECT 1 FROM mutes
      WHERE account_id = :account_id AND target_account_id = :target_account_id
    )
  SQL

  Notifying = value <<~SQL.squish
    SELECT EXISTS (
      SELECT 1 FROM mutes
      WHERE account_id = :account_id AND target_account_id = :target_account_id AND hide_notifications
    )
  SQL

  Any = value <<~SQL.squish
    SELECT EXISTS (
      SELECT 1 FROM mutes
      WHERE account_id = :account_id AND target_account_id = ANY(:target_account_ids::bigint[])
    )
  SQL

  NotifyingAny = value <<~SQL.squish
    SELECT EXISTS (
      SELECT 1 FROM mutes
      WHERE account_id = :account_id AND target_account_id = ANY(:target_account_ids::bigint[])
        AND hide_notifications
    )
  SQL

  # Stock inserted the association plus explicit timestamps and let the column
  # defaults supply everything else.
  Insert = one <<~SQL.squish
    INSERT INTO mutes (account_id, target_account_id, hide_notifications, expires_at, created_at, updated_at)
    VALUES (:account_id, :target_account_id, :hide_notifications, :expires_at, :now, :now)
    RETURNING {columns}
  SQL

  UpdateExpiry = exec 'UPDATE mutes SET expires_at = :expires_at, updated_at = :now WHERE id = :id AND account_id = :account_id AND target_account_id = :target_account_id'
  UpdateNotifications = exec 'UPDATE mutes SET hide_notifications = :hide_notifications, updated_at = :now WHERE id = :id AND account_id = :account_id AND target_account_id = :target_account_id'
  Delete = exec 'DELETE FROM mutes WHERE id = :id AND account_id = :account_id AND target_account_id = :target_account_id'

  ExcludedIds = column 'SELECT target_account_id FROM mutes WHERE account_id = :account_id'

  CrutchIds = column <<~SQL.squish
    SELECT target_account_id FROM mutes
    WHERE account_id = :account_id AND target_account_id = ANY(:target_account_ids::bigint[])
  SQL

  MutingMap = many <<~SQL.squish
    SELECT target_account_id, hide_notifications, expires_at FROM mutes
    WHERE account_id = :account_id AND target_account_id = ANY(:target_account_ids::bigint[])
  SQL

  # Stock: mutes joined to their target, `Account.without_suspended` targets
  # excluded, page keyed by mutes.id descending.
  Page = many <<~SQL.squish
    SELECT m.id, m.target_account_id, m.expires_at
    FROM mutes m
    JOIN accounts a ON a.id = m.target_account_id
    WHERE m.account_id = :account_id
      AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
      AND (NOT :has_max::boolean OR m.id < :max_id)
      AND (NOT :has_since::boolean OR m.id > :since_id)
    ORDER BY m.id DESC
    LIMIT :limit
  SQL

  # REST::MutedAccountSerializer's own lookup, kept separate from the page read.
  ExpiresAt = value <<~SQL.squish
    SELECT expires_at FROM mutes
    WHERE account_id = :account_id AND target_account_id = :target_account_id
    LIMIT 1
  SQL

  # MoveWorker's carry-over: local accounts muting the moved-from account,
  # batched on the mute primary key, as the association's find_each was.
  MutedByLocalBatch = many <<~SQL.squish
    SELECT m.*, a.username, a.domain
    FROM mutes m JOIN accounts a ON a.id = m.account_id
    WHERE m.target_account_id = :target_account_id AND a.domain IS NULL
      AND (NOT :has_after::boolean OR m.id > :after_id)
    ORDER BY m.id ASC
    LIMIT :limit
  SQL

  ExportedTargets = many <<~SQL.squish
    SELECT a.*, m.hide_notifications
    FROM mutes m JOIN accounts a ON a.id = m.target_account_id
    WHERE m.account_id = :account_id
    ORDER BY m.id DESC
  SQL

  ReattributeAccount = exec 'UPDATE mutes SET account_id = :account_id, updated_at = :now WHERE id = :id AND account_id = :previous_id'
  ReattributeTarget = exec 'UPDATE mutes SET target_account_id = :target_account_id, updated_at = :now WHERE id = :id AND target_account_id = :previous_id'

  PURGE_BATCH_SIZE = 1_000
  fragment :purge_batch_size, PURGE_BATCH_SIZE.to_s

  PurgeOwnerIds = column(<<~SQL.squish)
    SELECT id FROM mutes WHERE account_id = :account_id /*after*/ ORDER BY id ASC LIMIT {purge_batch_size}
  SQL
  PurgeOwnerIds.optional(:after, 'AND id > :after_id')

  PurgeTargetIds = column(<<~SQL.squish)
    SELECT id FROM mutes WHERE target_account_id = :account_id /*after*/ ORDER BY id ASC LIMIT {purge_batch_size}
  SQL
  PurgeTargetIds.optional(:after, 'AND id > :after_id')

  PurgeOwner = exec 'DELETE FROM mutes WHERE account_id = :account_id AND id = ANY(:ids::bigint[])'
  PurgeTarget = exec 'DELETE FROM mutes WHERE target_account_id = :account_id AND id = ANY(:ids::bigint[])'
end
