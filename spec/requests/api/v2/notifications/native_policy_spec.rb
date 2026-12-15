# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Notification policy summary' do
  include NotificationFixtureHelpers

  include_context 'with API authentication', oauth_scopes: 'read:notifications'

  let(:path) { '/api/v2/notifications/policy' }

  def read_policy(url = path, request_headers: headers)
    get url, headers: request_headers
    expect(response).to have_http_status(:ok)
    response.parsed_body.deep_symbolize_keys
  end

  def add_request(recipient, sender, notifications_count)
    seed_pending_request(account_id: recipient.id, from_account_id: sender.id, notifications_count:)
  end

  it 'returns defaults with the actual summary without writing a policy' do
    add_request(user.account, Fabricate(:remote_account), 8)

    expect do
      expect(read_policy).to include(for_private_mentions: 'filter', summary: { pending_requests_count: 1, pending_notifications_count: 8 })
    end.not_to change(NotificationPolicy, :count)
  end

  it 'serializes saved enums and excludes suspended and deleted senders and other owners' do
    NotificationPolicy.create!(account: user.account, for_not_following: :drop, for_not_followers: :filter,
                               for_new_accounts: :filter, for_private_mentions: :accept, for_limited_accounts: :drop, for_bots: :filter)
    add_request(user.account, Fabricate(:remote_account), 2)
    add_request(user.account, Fabricate(:remote_account), 7)
    add_request(user.account, Fabricate(:remote_account, suspended: true), 42)
    add_request(user.account, Fabricate(:remote_account, requested_deletion: true), 42)
    other_account = Fabricate(:account)
    add_request(other_account, Fabricate(:remote_account), 42)

    expect(read_policy("#{path}?account_id=#{other_account.id}")).to eq({
      for_not_following: 'drop', for_not_followers: 'filter', for_new_accounts: 'filter',
      for_private_mentions: 'accept', for_limited_accounts: 'drop', for_bots: 'filter',
      summary: { pending_requests_count: 2, pending_notifications_count: 9 },
    })
  end

  it 'includes every pending request in the aggregate even above 100', :aggregate_failures do
    senders = Fabricate.times(102, :remote_account)
    requests = senders.each_with_index.map do |sender, index|
      { account_id: user.account_id, from_account_id: sender.id, notifications_count: index % 9 }
    end
    requests.each { |request| seed_pending_request(**request) }

    expect(read_policy.fetch(:summary)).to eq(pending_requests_count: 102, pending_notifications_count: requests.sum { |row| row.fetch(:notifications_count) })
    expect(NotificationPolicy.find_by(account: user.account)).to be_nil
  end

  it 'does not let a cookie or a legacy experiment header change the visible policy' do
    add_request(user.account, Fabricate(:remote_account), 10)
    policy = read_policy

    expect(read_policy("#{path}/", request_headers: headers.merge('Cookie' => 'other=1', 'X-Qsql-Native' => '1'))).to eq(policy)
  end

  it 'authorizes HEAD like GET and does not include a response body', :aggregate_failures do
    head path, headers: headers
    expect(response).to have_http_status(:ok)
    expect(response.body).to be_empty

    head path
    expect(response).to have_http_status(:unauthorized)
  end
end
