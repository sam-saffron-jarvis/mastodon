# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed grouped unread notifications', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:notifications') }
  let(:sender) { Fabricate(:account) }
  let(:path) { '/api/v2/notifications/unread_count' }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'counts distinct groups and recent ungrouped notifications without counting filtered or suspended senders', :aggregate_failures do
    old = add_notification
    create_marker(user, timeline: 'notifications', last_read_id: old.id)
    add_notification(group_key: 'follow-fixture')
    add_notification(group_key: 'follow-fixture')
    add_notification
    add_notification(filtered: true)
    add_notification(from_account: Fabricate(:account, suspended_at: Time.current))
    expect(NativePolledReadQueries::DefaultGroupedUnread).to receive(:call).with(anything, account_id: user.account_id, marker: old.id, limit: 100).once.and_call_original

    unread

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['count']).to eq(2)
  end

  it 'keeps the marker seen before the count' do
    notification = add_notification
    marker = create_marker(user, timeline: 'notifications', last_read_id: 0)
    allow(NativeMarkerQueries::Notification).to receive(:call).and_wrap_original do |read, db, **binds|
      read.call(db, **binds).tap do
        on_separate_database_connection(ApplicationRecord) { NativeMarker.update(user, 'notifications' => { last_read_id: notification.id }) }
      end
    end
    expect(NativePolledReadQueries::DefaultGroupedUnread).to receive(:call).with(anything, account_id: user.account_id, marker: marker.last_read_id, limit: 100).once.and_call_original

    unread

    expect(response.parsed_body['count']).to eq(1)
  end

  it 'falls back with the previously read marker when the count read declines' do
    item = add_notification
    create_marker(user, timeline: 'notifications', last_read_id: item.id)
    expect(NativeMarkerQueries::Notification).to receive(:call).once.and_call_original
    expect(NativePolledReadQueries::DefaultGroupedUnread).to receive(:call).once.and_return(nil)

    unread

    expect(response.parsed_body['count']).to eq(0)
  end

  it 'keeps query variants on the stock count' do
    add_notification(filtered: true)
    expect(NativePolledReadQueries::DefaultGroupedUnread).not_to receive(:call)

    unread(query: '?include_filtered=true')

    expect(response.parsed_body['count']).to eq(1)
  end

  it 'preserves scope denial before the count or marker read' do
    token.update!(scopes: 'read:accounts')
    expect(NativeMarkerQueries::Notification).not_to receive(:call)
    expect(NativePolledReadQueries::DefaultGroupedUnread).not_to receive(:call)

    unread

    expect(response).to have_http_status(:forbidden)
  end

  def add_notification(from_account: sender, group_key: nil, filtered: false)
    Notification.create!(account: user.account, from_account:, activity: Fabricate(:status, account: from_account), type: :status, group_key:, filtered:)
  end

  def unread(query: '')
    headers
    ApplicationRecord.connection_pool.release_connection
    get "#{path}#{query}", headers: headers, env: { 'REQUEST_URI' => "#{path}#{query}" }
  end
end
