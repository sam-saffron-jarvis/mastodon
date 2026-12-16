# frozen_string_literal: true

class UnpublishAnnouncementWorker
  include Sidekiq::Worker

  def perform(announcement_id)
    payload = { event: :'announcement.delete', payload: announcement_id.to_s }.to_json

    Announcements::Broadcast.call(payload)
  end
end
