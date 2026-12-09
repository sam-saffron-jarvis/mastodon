# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin Announcements' do
  describe 'POST /admin/announcements' do
    before { sign_in Fabricate(:admin_user) }

    it 'gracefully handles invalid nested params' do
      post admin_announcements_path(announcement: 'invalid')

      expect(response)
        .to have_http_status(400)
    end
  end

  describe 'DELETE /admin/announcements/:id' do
    before { sign_in Fabricate(:admin_user) }

    it 'removes the announcement and its reactions without publishing individual reactions', :aggregate_failures do
      announcement = Fabricate(:announcement)
      Fabricate.times(2, :announcement_reaction, announcement:)
      unrelated = Fabricate(:announcement_reaction)

      expect { delete admin_announcement_path(announcement) }
        .to not_change(PublishAnnouncementReactionWorker.jobs, :size)

      expect(response).to redirect_to(admin_announcements_path)
      expect(Announcement.exists?(announcement.id)).to be(false)
      expect(ActiveRecord::Base.connection.select_values('SELECT id FROM announcement_reactions'))
        .to contain_exactly(unrelated.id)
      expect(UnpublishAnnouncementWorker.jobs.last['args']).to eq([announcement.id])
    end
  end
end
