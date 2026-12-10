# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed v2 notification clear', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:notifications'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'clears only owned rows without reconciling notification requests', :aggregate_failures do
    sender = Fabricate(:remote_account)
    status = Fabricate(:status, account: sender)
    Fabricate(:notification, account: user.account, activity: status, type: :mention, filtered: true)
    foreign = Fabricate(:notification)
    pending = NotificationRequest.create!(account: user.account, from_account: sender, last_status: status)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeNotificationClearQueries::DeleteAll).not_to receive(:call)

    clear_notifications

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq({})
    expect(user.account.notifications).to be_empty
    expect(Notification.exists?(foreign.id)).to be(true)
    expect(pending.reload.notifications_count).to eq(1)
  end

  it 'leaves a noncanonical query on stock authorization' do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    clear_notifications('?unused=1')

    expect(response).to have_http_status(:ok)
  end

  def clear_notifications(query = '')
    path = "/api/v2/notifications/clear#{query}"
    auth_headers = headers
    ApplicationRecord.connection_pool.release_connection
    post path, headers: auth_headers, env: { 'REQUEST_URI' => path }
  end
end
