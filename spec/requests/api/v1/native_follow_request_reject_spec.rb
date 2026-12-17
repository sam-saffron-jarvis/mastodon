# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed follow request rejection', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:follows'

  let(:sender) { Fabricate(:remote_account, protocol: :activitypub) }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'rejects the owned pending request, with only the usual remote delivery', :aggregate_failures do
    pending = FollowRequests.create!(account: sender, target_account: user.account)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    reject_follow(sender)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: sender.id.to_s, followed_by: false)
    expect(FollowRequests.find(pending.id)).to be_nil
    expect(sender).not_to be_following(user.account)
    expect(ActivityPub::DeliveryWorker).to have_enqueued_sidekiq_job(a_string_including('"type":"Reject"'), user.account_id, sender.inbox_url).once
    expect(LocalNotificationWorker).not_to have_enqueued_sidekiq_job
  end

  it 'leaves a request for another recipient untouched', :aggregate_failures do
    recipient = Fabricate(:account)
    pending = FollowRequests.create!(account: sender, target_account: recipient)
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    reject_follow(sender)

    expect(response).to have_http_status(:not_found)
    expect(FollowRequests.find_pair(sender.id, recipient.id).id).to eq(pending.id)
    expect(ActivityPub::DeliveryWorker).not_to have_enqueued_sidekiq_job
  end

  def reject_follow(account)
    url = "/api/v1/follow_requests/#{account.id}/reject"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    post url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
