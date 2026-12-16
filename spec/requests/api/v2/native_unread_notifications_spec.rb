# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Grouped unread notifications' do
  include_context 'with API authentication', oauth_scopes: 'read:notifications'

  let(:sender) { Fabricate(:account) }
  let(:path) { '/api/v2/notifications/unread_count' }

  it 'counts recent groups and ungrouped notifications but excludes unavailable senders and other owners', :aggregate_failures do
    old = add_notification
    create_marker(user, timeline: 'notifications', last_read_id: old.id)
    add_notification(group_key: 'follow-fixture', type: :follow)
    add_notification(group_key: 'follow-fixture', type: :follow, from_account: Fabricate(:account))
    add_notification
    add_notification(filtered: true)
    add_notification(from_account: Fabricate(:remote_account, suspended: true))
    add_notification(from_account: Fabricate(:remote_account, requested_deletion: true))
    Fabricate(:notification, group_key: 'different-owner')

    expect(unread_count).to eq(2)
    expect(unread_count(limit: 1)).to eq(1)
    expect(unread_count(limit: 0)).to eq(0)
    expect(unread_count(grouped_types: %w(reblog))).to eq(3)
  end

  it 'uses the marker read before counting even if the marker changes concurrently', :clean_committed_records, use_transactional_tests: false do
    notification = add_notification
    create_marker(user, timeline: 'notifications', last_read_id: 0)
    allow(NativeMarkerQueries::Notification).to receive(:call).and_wrap_original do |read, db, **binds|
      value = read.call(db, **binds)
      on_separate_database_connection(ApplicationRecord) { NativeMarker.update(user, 'notifications' => { last_read_id: notification.id }) }
      value
    end

    expect(unread_count).to eq(1)
    expect(unread_count).to eq(0)
  end

  it 'honors type and filtered options independently of diagnostic headers', :aggregate_failures do
    add_notification(filtered: true)
    add_notification(type: :follow)

    expect(unread_count(types: %w(status))).to eq(0)
    expect(unread_count(types: %w(status), include_filtered: 'true')).to eq(1)
    expect(unread_count(exclude_types: %w(status))).to eq(1)
    expect(unread_count(types: %w(future_type))).to eq(0)
    expect(unread_count(grouped_types: 'follow')).to eq(1)

    get path, headers: headers.merge('X-Qsql-Native' => '1'), params: { include_filtered: 'true' }
    expect(response.parsed_body[:count]).to eq(2)
  end

  context 'with a different read scope' do
    let(:scopes) { 'read:accounts' }

    it 'denies access before reading the marker' do
      expect(NativeMarkerQueries::Notification).not_to receive(:call)

      get path, headers: headers

      expect(response).to have_http_status(:forbidden)
    end
  end

  def add_notification(from_account: sender, group_key: nil, filtered: false, type: :status)
    activity = if type == :follow
                 Fabricate(:follow, account: from_account, target_account: user.account)
               else
                 Fabricate(:status, account: from_account)
               end
    Fabricate(:notification, account: user.account, activity:, type:, group_key:, filtered:)
  end

  def unread_count(**params)
    get path, headers: headers, params: params
    expect(response).to have_http_status(:ok)
    response.parsed_body[:count]
  end
end
