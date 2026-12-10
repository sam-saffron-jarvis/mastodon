# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Direct browser notifications marker index', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:statuses write:statuses'
  include_context 'with direct browser index reads'

  let(:browser_path) { '/api/v1/markers?timeline%5B%5D=notifications' }
  let(:browser_gate) { :notifications_marker_request? }

  it 'returns only the owned notifications marker and the stock headers without Active Record work', :aggregate_failures do
    create_marker(user, timeline: 'home', last_read_id: 111)
    create_marker(Fabricate(:user), timeline: 'notifications', last_read_id: 222)
    updated_at = Time.utc(2026, 3, 15, 12, 34, 56, 789_123)
    create_marker(user, timeline: 'notifications', last_read_id: 9_007_199_254_740_993, lock_version: 7, updated_at:)
    stock = browser_read(stock: true)

    actual = nil
    events, checkouts = observe_browser_read { actual = browser_read }

    expect(actual).to eq(stock)
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq('application/json')
    expect(response.headers['Cache-Control']).to include('private', 'no-store')
    expect(response.headers['Vary']).to include('Authorization')
    expect(response.parsed_body).to eq('notifications' => {
      'last_read_id' => '9007199254740993', 'version' => 7, 'updated_at' => '2026-03-15T12:34:56.789Z',
    })
    expect(qsql_labels(events)).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner NativeMarkerQueries::Index))
    expect(events.map(&:name).uniq).to eq(['sql.qsql'])
    expect(checkouts).to be_empty
  end

  it 'returns an empty object, not a null key or the home marker, when notifications is absent', :aggregate_failures do
    create_marker(user, timeline: 'home', last_read_id: 111)
    create_marker(Fabricate(:user), timeline: 'notifications', last_read_id: 222)

    events = browser_read_events { browser_read }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq({})
    expect(qsql_labels(events)).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner NativeMarkerQueries::Index))
  end

  it 'keeps scalar, multi-timeline, absent, and cookie requests on the existing reader', :aggregate_failures do
    create_marker(user, timeline: 'notifications', last_read_id: 222)
    create_marker(user, timeline: 'home', last_read_id: 111)
    [
      ['/api/v1/markers?timeline=notifications', headers, %w(notifications)],
      ["#{browser_path}&timeline%5B%5D=home", headers, %w(home notifications)],
      ['/api/v1/markers', headers, []],
      [browser_path, headers.merge('Cookie' => 'other=present'), %w(notifications)],
    ].each do |path, request_headers, keys|
      events = browser_read_events { browser_read(path, request_headers:) }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.keys).to match_array(keys)
      expect(qsql_labels(events)).to eq(keys.empty? ? [] : ['NativeMarkerQueries::Index'])
    end
  end

  it 'does not reuse the throttle snapshot after a same-request revoke clears the cache', :aggregate_failures do
    revoke_after_rack_authentication

    events = browser_read_events { browser_read }
    expect(response).to have_http_status(:unauthorized)
    expect(qsql_labels(events)).to eq(%w(NativeApiAuthQueries::RequestToken))
  end

  it 'leaves POST on the existing versioned write path even with the captured query string', :aggregate_failures do
    create_marker(user, timeline: 'notifications', last_read_id: 10, lock_version: 7)
    ApplicationRecord.connection_pool.release_connection

    events = browser_read_events do
      post browser_path, headers: headers, params: { notifications: { last_read_id: '11' } }, as: :json
    end

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to match('notifications' => { 'last_read_id' => '11', 'version' => 8, 'updated_at' => be_present })
    expect(qsql_labels(events)).to eq(%w(NativeMarkerQueries::Owned NativeMarkerQueries::Update))
    expect(marker_rows(user)).to eq([['notifications', 11, 8]])
  end
end
