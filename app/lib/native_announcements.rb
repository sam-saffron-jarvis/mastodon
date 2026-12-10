# frozen_string_literal: true

module NativeAnnouncements
  Queries = NativeAnnouncementQueries
  Result = Data.define(:announcements, :muted_ids, :reactions)

  # Select a source only at the existing serializer read. A previous painter
  # step can have opened a Rails lease or populated its query cache.
  module SerializerSource
    def self.with(connection_owner:, &block)
      result = HomeTimelineDatabase.read_status_creation(connection_owner) do |db|
        next unless db.pg.transaction_status == PG::PQTRANS_IDLE && db.pg.pipeline_status == PG::PQ_PIPELINE_OFF

        [block.call(db)]
      end
      # The wrapper distinguishes an executed mute miss from an unavailable read.
      result ? result.first : Qsql.source.with(connection_owner:, &block)
    end
  end

  module_function

  def unscoped?
    !Announcement.current_scope && !Announcement.global_current_scope && !Announcement.default_scopes?
  end

  def load_direct
    return unless unscoped? && !Rails.application.config.qsql.skip_boot && ENV['QSQL_SKIP_BOOT'] != '1'

    # Do not prefetch anything for the painter. The stock serializer still
    # formats content and reads mutes, associations and reactions in its order.
    HomeTimelineDatabase.read_status_creation(Announcement) do |db|
      Queries::PublishedRecords.call(db, published: true)
    end
  end

  def load(account_id)
    reactions_enabled = !Rails.configuration.x.mastodon.disable_announcement_reactions
    published, muted, reactions = Qsql.with do |db|
      db.pipeline do |batch|
        [batch.call(Queries::Published), batch.call(Queries::Muted, account_id:),
         (batch.call(Queries::Reactions, account_id:) if reactions_enabled)]
      end
    end

    rows = published.value
    return :status_references if rows.any?(&:has_statuses)
    return :rich_text if rows.any? { |row| rich_text?(row.attributes.fetch('text')) }

    reaction_rows = reactions ? reactions.value : []
    return :custom_reactions if reaction_rows.any?(&:custom_emoji_id)

    # The stock ORDER BY has no tie breaker; do not invent one for either array.
    announcement_tie = rows.each_cons(2).any? { |a, b| a.chronology == b.chronology }
    reaction_tie = reaction_rows.each_cons(2).any? do |a, b|
      a.announcement_id == b.announcement_id && a.chronology == b.chronology
    end
    return :ambiguous_order if announcement_tie || reaction_tie

    grouped = reaction_rows.group_by(&:announcement_id).transform_values do |group|
      group.map do |row|
        AnnouncementReactions::Reaction.new('name' => row.name, 'custom_emoji_id' => nil, 'count' => row.count, 'me' => row.me)
      end
    end
    Result.new(rows.map { |row| Announcement.instantiate(row.attributes) }, muted.value.to_set, grouped)
  end

  def rich_text?(text)
    Account::MENTION_RE.match?(text) || CustomEmoji::SCAN_RE.match?(text) || Extractor.extract_hashtags(text).any?
  end
end
