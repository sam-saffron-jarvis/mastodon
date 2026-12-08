# frozen_string_literal: true

module NativeAnnouncements
  Queries = NativeAnnouncementQueries
  Result = Data.define(:announcements, :muted_ids, :reactions)
  Reaction = Data.define(:name, :count, :me) do
    def custom_emoji = nil
  end

  module_function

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
    return :ambiguous_order if rows.each_cons(2).any? { |a, b| a.chronology == b.chronology } ||
                               reaction_rows.each_cons(2).any? { |a, b| a.announcement_id == b.announcement_id && a.chronology == b.chronology }

    grouped = reaction_rows.group_by(&:announcement_id).transform_values do |group|
      group.map { |row| Reaction.new(row.name, row.count, row.me) }
    end
    Result.new(rows.map { |row| Announcement.instantiate(row.attributes) }, muted.value.to_set, grouped)
  end

  def rich_text?(text)
    Account::MENTION_RE.match?(text) || CustomEmoji::SCAN_RE.match?(text) || Extractor.extract_hashtags(text).any?
  end
end
