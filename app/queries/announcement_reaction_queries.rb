# frozen_string_literal: true

# Every announcement_reactions statement in the application. The
# AnnouncementReaction ActiveRecord model is retired; this module is the only
# remaining SQL surface for the table.
module AnnouncementReactionQueries
  extend Qsql::Queries

  # Announcement#reactions without a viewer. Stock selected the grouped name and
  # custom emoji, counted every row and ordered the groups by the first reaction.
  GroupedCounts = many(<<~SQL.squish)
    SELECT name, custom_emoji_id, COUNT(*) AS count, FALSE AS me
    FROM announcement_reactions
    WHERE announcement_id = :announcement_id
    GROUP BY announcement_id, name, custom_emoji_id
    ORDER BY MIN(created_at) ASC
  SQL

  # The same read with the viewer's `me` flag. The retired
  # `value_for_reaction_me_column` correlated on announcement and name only, not
  # on the custom emoji, so keep that exact existence test.
  GroupedCountsForAccount = many(<<~SQL.squish)
    SELECT name, custom_emoji_id, COUNT(*) AS count,
           EXISTS(
             SELECT 1
             FROM announcement_reactions inner_reactions
             WHERE inner_reactions.account_id = :account_id
               AND inner_reactions.announcement_id = announcement_reactions.announcement_id
               AND inner_reactions.name = announcement_reactions.name
           ) AS me
    FROM announcement_reactions
    WHERE announcement_id = :announcement_id
    GROUP BY announcement_id, name, custom_emoji_id
    ORDER BY MIN(created_at) ASC
  SQL

  # PublishAnnouncementReactionWorker's group for one name. Stock grouped the
  # name-filtered relation and took its first row; there is no ORDER BY.
  GroupedForName = many(<<~SQL.squish)
    SELECT name, custom_emoji_id, COUNT(*) AS count, FALSE AS me
    FROM announcement_reactions
    WHERE announcement_id = :announcement_id AND name = :name
    GROUP BY announcement_id, name, custom_emoji_id
  SQL

  # ReactionValidator's `new_reaction?`: any row for this announcement and name,
  # regardless of account.
  ExistsByName = value(<<~SQL.squish)
    SELECT 1 AS one FROM announcement_reactions
    WHERE announcement_id = :announcement_id AND name = :name
    LIMIT 1
  SQL

  # ReactionValidator's reaction cap: distinct names other than the candidate.
  DistinctNameCount = value(<<~SQL.squish)
    SELECT COUNT(DISTINCT name) FROM announcement_reactions
    WHERE announcement_id = :announcement_id AND name != :name
  SQL

  # ReactionsController#destroy's scoped lookup; the unique index makes this at
  # most one row. Predicate order follows the retired association scope, then
  # `where(account:)`, then `find_by!(name:)`.
  FindIdForAccountAndName = value(<<~SQL.squish)
    SELECT id FROM announcement_reactions
    WHERE announcement_id = :announcement_id AND account_id = :account_id AND name = :name
    LIMIT 1
  SQL

  # The retired model's INSERT. Columns keep the table definition's order; no
  # ON CONFLICT, so a uniqueness violation still reaches the caller as
  # Mastodon::Persistence::RecordNotUnique.
  Insert = value(<<~SQL.squish)
    INSERT INTO announcement_reactions (account_id, announcement_id, created_at, custom_emoji_id, name, updated_at)
    VALUES (:account_id, :announcement_id, :now, :custom_emoji_id, :name, :now)
    RETURNING id
  SQL

  Delete = exec 'DELETE FROM announcement_reactions WHERE id = :id'

  # Same unsorted scan as the dependent association; only the IDs are needed.
  IdsForAnnouncement = column 'SELECT id FROM announcement_reactions WHERE announcement_id = :announcement_id'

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
