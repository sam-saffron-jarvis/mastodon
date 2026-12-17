# frozen_string_literal: true

class Announcements::Page < Data.define(:announcements, :muted_ids, :reactions)
  def self.load(account_id)
    announcements = Announcement.published
    return new([], Set.new, {}) if announcements.empty?

    binds = { account_id:, announcement_ids: announcements.map(&:id) }
    muted, reactions = Announcement.read do |db|
      db.pipeline do |batch|
        [batch.call(Announcements::Queries::MutedIds, **binds),
         (batch.call(Announcements::Queries::PageReactions, **binds) if announcements.first.reactions_allowed)]
      end
    end
    grouped = reactions ? reactions.value : {}
    emojis = AnnouncementReactions.custom_emojis(grouped.values.flatten)
    rows = grouped.transform_values { |group| group.map { |row| AnnouncementReactions.display(row, emojis) } }
    new(announcements, muted.value.to_set, rows)
  end
end
