# frozen_string_literal: true

class PublishAnnouncementReactionWorker
  include Sidekiq::Worker

  def perform(announcement_id, name)
    announcement = Announcement.find_published!(announcement_id)

    reaction = AnnouncementReactions.grouped_for_name(announcement_id: announcement.id, name: name)
    reaction ||= AnnouncementReactions::Reaction.new(name: name)

    payload = InlineRenderer.render(reaction, nil, :reaction).tap { |h| h[:announcement_id] = announcement_id.to_s }
    payload = { event: :'announcement.reaction', payload: payload }.to_json

    Announcements::Broadcast.call(payload)
  rescue Mastodon::Persistence::RecordNotFound
    true
  end
end
