# frozen_string_literal: true

# Replacement for the retired AnnouncementReaction ActiveRecord model. It owns
# the grouped reaction counts for an announcement (including the viewer's `me`
# flag), the reaction write with its two abuse caps, the scoped destroy, the
# announcement-dependent delete and the after-commit publish intent. Every read
# and write is a named statement in AnnouncementReactionQueries.
module AnnouncementReactions
  Queries = AnnouncementReactionQueries

  module_function

  # `Announcement#reactions`: the count read with the custom emoji records the
  # retired `Preloader` loaded in a second statement.
  def counts(announcement_id:, account_id: nil)
    rows = Queries.db do |db|
      if account_id
        Queries::GroupedCountsForAccount.call(db, announcement_id:, account_id:)
      else
        Queries::GroupedCounts.call(db, announcement_id:)
      end
    end
    return [] if rows.empty?

    emojis = custom_emojis(rows)
    rows.map { |row| display(row, emojis) }
  end

  def display(row, emojis)
    Reaction.new(name: row.name, custom_emoji_id: row.custom_emoji_id, count: row.count, me: row.me,
                 custom_emoji: emojis[row.custom_emoji_id])
  end

  # PublishAnnouncementReactionWorker's group for one name; nil when no row
  # exists, where stock fell back to a new unsaved record with count 0.
  def grouped_for_name(announcement_id:, name:)
    row = Queries.db { |db| Queries::GroupedForName.call(db, announcement_id:, name:) }.first
    return nil unless row

    Reaction.new(
      name: row.name,
      custom_emoji_id: row.custom_emoji_id,
      count: row.count,
      me: row.me,
      custom_emoji: (CustomEmoji.find_by(id: row.custom_emoji_id) if row.custom_emoji_id)
    )
  end

  # ReactionValidator's `new_reaction?`. The announcement column is NOT NULL, so
  # an unsaved owner answers false without a statement, as stock's `IS NULL`
  # predicate always did.
  def exists?(announcement_id:, name:)
    return false if announcement_id.nil?

    !Queries.db { |db| Queries::ExistsByName.call(db, announcement_id:, name:) }.nil?
  end

  # ReactionValidator's cap: distinct names other than the candidate, again
  # false without a statement for an unsaved owner.
  def distinct_name_count(announcement_id:, name:)
    return 0 if announcement_id.nil?

    Queries.db { |db| Queries::DistinctNameCount.call(db, announcement_id:, name:) }
  end

  # `announcement.announcement_reactions.create!(account:, name:)`: validation
  # and INSERT share the save transaction, and the publish intent is enqueued
  # only after the outermost commit. A uniqueness violation rolls back and
  # reaches the controller as Mastodon::Persistence::RecordNotUnique, as stock did.
  def create!(account_id:, announcement_id:, name:)
    reaction = Reaction.new(account_id:, announcement_id:, name:)

    Mastodon::Persistence.with_pg_errors(translate_cancellation: false) do
      Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, transaction|
        raise Mastodon::Persistence::RecordInvalid, reaction unless reaction.valid?

        # Rails binds six digits; PG would round a raw nanosecond timestamp.
        id = Queries::Insert.call(
          db,
          account_id:,
          announcement_id:,
          custom_emoji_id: reaction.custom_emoji_id,
          name: reaction.name,
          now: Time.now.utc.floor(6)
        )
        transaction.after_commit { PublishAnnouncementReactionWorker.perform_async(announcement_id, reaction.name) }
        id
      end
    end
  end

  # Keep the scoped lookup in the controller's before_action, outside the
  # destroy transaction. These are the retired association's bound predicates.
  def find_id!(account_id:, announcement_id:, name:)
    id = Queries.db { |db| Queries::FindIdForAccountAndName.call(db, account_id:, announcement_id:, name:) }
    return id if id

    message = <<~SQL.squish
      Couldn't find AnnouncementReaction with [WHERE "announcement_reactions"."announcement_id" = $1
      AND "announcement_reactions"."account_id" = $2 AND "announcement_reactions"."name" = $3]
    SQL
    raise Mastodon::Persistence::RecordNotFound.new(message, 'AnnouncementReaction', 'id')
  end

  def destroy!(id:, announcement_id:, name:)
    Mastodon::Persistence.with_pg_errors(translate_cancellation: false) do
      Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, transaction|
        # Rails only runs the destroy commit callback when the DELETE affected
        # a row. Another request may have won since the scoped lookup.
        deleted = Queries::Delete.call(db, id:)
        transaction.after_commit { PublishAnnouncementReactionWorker.perform_async(announcement_id, name) } if deleted.positive?
      end
    end
  end

  # Match the dependent destroy's snapshot and per-row deletes in the parent
  # transaction. Leave late rows to the parent FK cascade; do not publish.
  def delete_for_announcement(announcement_id)
    return if announcement_id.nil?

    Queries.db do |db|
      Queries::IdsForAnnouncement.call(db, announcement_id:).sum { |id| Queries::Delete.call(db, id:) }
    end
  end

  # The preloader's second statement: one lookup for every distinct custom emoji
  # the grouped read referenced.
  def custom_emojis(rows)
    ids = rows.filter_map(&:custom_emoji_id).uniq
    return {} if ids.empty?

    CustomEmoji.by_ids(ids).index_by(&:id)
  end

  # A non-persisted reaction: the grouped count row the read paths serialize, and
  # the validating record the write path saves.
  class Reaction
    include ActiveModel::Model
    include ActiveModel::Serialization
    include ActiveModel::Validations::Callbacks

    attr_accessor :account_id, :announcement_id, :name, :custom_emoji_id, :count, :me, :custom_emoji

    before_validation :set_custom_emoji, if: :name?

    validates :name, presence: true
    validates_with ReactionValidator

    def self.i18n_scope = :activerecord
    def self.model_name = (@model_name ||= ActiveModel::Name.new(self, nil, 'AnnouncementReaction'))

    def initialize(attributes = {})
      @count = 0
      @me = false
      super
    end

    def name? = name.present?

    private

    # The retired `before_validation`: a local, enabled custom emoji with this
    # shortcode becomes the association, otherwise the id stays nil.
    def set_custom_emoji
      self.custom_emoji = CustomEmoji.for_reaction(name)
      self.custom_emoji_id = custom_emoji&.id
    end
  end
end
