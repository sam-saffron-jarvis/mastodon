# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed announcement reaction addition', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:favourites'

  let(:announcement) { Fabricate(:announcement) }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'adds the exact decoded keycap and enqueues its normal publish intent', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    add_reaction('1%EF%B8%8F%E2%83%A3')

    expect(response).to have_http_status(:ok)
    expect(AnnouncementReactions.find_id!(account_id: user.account_id, announcement_id: announcement.id, name: '1️⃣')).to be_present
    expect(PublishAnnouncementReactionWorker).to have_enqueued_sidekiq_job(announcement.id, '1️⃣').once
  end

  it 'keeps query-bearing requests on stock authorization', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    add_reaction('%F0%9F%98%82?unused=1')

    expect(response).to have_http_status(:ok)
    expect(AnnouncementReactions.find_id!(account_id: user.account_id, announcement_id: announcement.id, name: '😂')).to be_present
  end

  def add_reaction(name)
    url = "/api/v1/announcements/#{announcement.id}/reactions/#{name}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    put url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
