# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed announcement reaction removal', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:favourites'

  let(:announcement) { Fabricate(:announcement) }
  let(:other) { Fabricate(:account) }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'removes only the viewer’s decoded keycap and enqueues its publish intent', :aggregate_failures do
    Fabricate(:announcement_reaction, account: user.account, announcement:, name: '1️⃣')
    foreign = Fabricate(:announcement_reaction, account: other, announcement:, name: '1️⃣')
    PublishAnnouncementReactionWorker.clear
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    remove_reaction

    expect(response).to have_http_status(:ok)
    expect(AnnouncementReactions.find_id!(account_id: other.id, announcement_id: announcement.id, name: '1️⃣')).to eq(foreign.id)
    expect { AnnouncementReactions.find_id!(account_id: user.account_id, announcement_id: announcement.id, name: '1️⃣') }.to raise_error(ActiveRecord::RecordNotFound)
    expect(PublishAnnouncementReactionWorker).to have_enqueued_sidekiq_job(announcement.id, '1️⃣').once
  end

  it 'does not remove another viewer’s reaction or publish anything', :aggregate_failures do
    foreign = Fabricate(:announcement_reaction, account: other, announcement:, name: '1️⃣')
    PublishAnnouncementReactionWorker.clear
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    remove_reaction

    expect(response).to have_http_status(:not_found)
    expect(AnnouncementReactions.find_id!(account_id: other.id, announcement_id: announcement.id, name: '1️⃣')).to eq(foreign.id)
    expect(PublishAnnouncementReactionWorker).not_to have_enqueued_sidekiq_job
  end

  def remove_reaction
    url = "/api/v1/announcements/#{announcement.id}/reactions/1%EF%B8%8F%E2%83%A3"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    delete url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
