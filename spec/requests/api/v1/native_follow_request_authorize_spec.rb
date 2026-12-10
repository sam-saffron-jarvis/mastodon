# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed follow request acceptance', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:follows'

  let(:sender) { Fabricate(:account) }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'accepts the pending request with its follow options and sends the normal notification', :aggregate_failures do
    FollowRequests.create!(account: sender, target_account: user.account, show_reblogs: false, notify: true)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    authorize_follow(sender)

    follow = Follow.find_by!(account: sender, target_account: user.account)
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: sender.id.to_s, followed_by: true)
    expect(follow).to have_attributes(show_reblogs: false, notify: true)
    expect(FollowRequests.find_pair(sender.id, user.account_id)).to be_nil
    expect(LocalNotificationWorker).to have_enqueued_sidekiq_job(user.account_id, follow.id, 'Follow', 'follow').once
  end

  it 'does not approve another recipient’s request', :aggregate_failures do
    recipient = Fabricate(:account)
    pending = FollowRequests.create!(account: sender, target_account: recipient)
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    authorize_follow(sender)

    expect(response).to have_http_status(:not_found)
    expect(FollowRequests.find_pair(sender.id, recipient.id).id).to eq(pending.id)
    expect(sender).not_to be_following(user.account)
  end

  def authorize_follow(account)
    url = "/api/v1/follow_requests/#{account.id}/authorize"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    post url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
