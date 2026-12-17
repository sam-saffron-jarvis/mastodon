# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Announcement reaction addition', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:favourites'

  let(:announcement) { Fabricate(:announcement) }

  it 'adds the exact decoded keycap and enqueues its normal publish intent', :aggregate_failures do
    add_reaction('1%EF%B8%8F%E2%83%A3')

    expect(response).to have_http_status(:ok)
    expect(AnnouncementReactions.find_id!(account_id: user.account_id, announcement_id: announcement.id, name: '1️⃣')).to be_present
    expect(PublishAnnouncementReactionWorker).to have_enqueued_sidekiq_job(announcement.id, '1️⃣').once
  end

  it 'ignores an unused query parameter when creating a reaction', :aggregate_failures do
    add_reaction('%F0%9F%98%82?unused=1')

    expect(response).to have_http_status(:ok)
    expect(AnnouncementReactions.find_id!(account_id: user.account_id, announcement_id: announcement.id, name: '😂')).to be_present
  end

  def add_reaction(name)
    url = "/api/v1/announcements/#{announcement.id}/reactions/#{name}"
    request_headers = headers
    put url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
