# frozen_string_literal: true

# Every announcement_mutes statement used by the replacement module. Reads and
# writes lease the current ApplicationRecord connection so role switching and an
# open Rails transaction stay authoritative.
module AnnouncementMuteQueries
  extend Qsql::Queries

  # The find half of the retired `find_or_create_by!`. The unique index makes
  # this at most one row, and there is no published filter (the serializer's
  # `exists?` had none either).
  FindId = value(<<~SQL.squish)
    SELECT id FROM announcement_mutes
    WHERE account_id = :account_id AND announcement_id = :announcement_id
    LIMIT 1
  SQL

  # `create_or_find_by!`'s inside-a-transaction retry: the winner is read under
  # a row lock so a concurrent DELETE cannot make the retry stale.
  LockedFindId = value(<<~SQL.squish)
    SELECT id FROM announcement_mutes
    WHERE account_id = :account_id AND announcement_id = :announcement_id
    LIMIT 1
    FOR UPDATE
  SQL

  Exists = value(<<~SQL.squish)
    SELECT 1 AS one FROM announcement_mutes
    WHERE account_id = :account_id AND announcement_id = :announcement_id
    LIMIT 1
  SQL

  # No ON CONFLICT: a lost uniqueness race must reach the savepoint rollback and
  # the `create_or_find_by!` retry, exactly as the retired model's INSERT did.
  Insert = value(<<~SQL.squish)
    INSERT INTO announcement_mutes (account_id, announcement_id, created_at, updated_at)
    VALUES (:account_id, :announcement_id, :now, :now)
    RETURNING id
  SQL

  DeleteForAccount = exec(<<~SQL.squish)
    DELETE FROM announcement_mutes WHERE account_id = :account_id
  SQL

  DeleteForAnnouncement = exec(<<~SQL.squish)
    DELETE FROM announcement_mutes WHERE announcement_id = :announcement_id
  SQL

  def self.db(source: Qsql.source, &block)
    translate_errors do
      source.with(connection_owner: ApplicationRecord, &block)
    end
  end

  PG_ERRORS = {
    PG::UniqueViolation => Mastodon::Persistence::RecordNotUnique,
    PG::NotNullViolation => Mastodon::Persistence::NotNullViolation,
    PG::ForeignKeyViolation => Mastodon::Persistence::InvalidForeignKey,
    PG::CheckViolation => Mastodon::Persistence::CheckViolation,
    PG::ExclusionViolation => Mastodon::Persistence::ExclusionViolation,
    PG::NumericValueOutOfRange => Mastodon::Persistence::RangeError,
    PG::StringDataRightTruncation => Mastodon::Persistence::ValueTooLong,
    PG::TRSerializationFailure => Mastodon::Persistence::SerializationFailure,
    PG::TRDeadlockDetected => Mastodon::Persistence::Deadlocked,
  }.freeze

  # Rails wraps these PostgreSQL failures in ActiveRecord errors; qsql passes
  # them through, so the translated class keeps controller/error behaviour.
  def self.translate_errors
    yield
  rescue PG::Error => e
    target = PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
    raise unless target

    raise target, "#{e.class}: #{e.message}"
  end
end
