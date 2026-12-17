# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Owned marker index', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:statuses write:statuses'
  let(:browser_path) { '/api/v1/markers?timeline%5B%5D=notifications' }

  it 'returns only the owned notifications marker and private cache headers', :aggregate_failures do
    create_marker(user, timeline: 'home', last_read_id: 111)
    create_marker(Fabricate(:user), timeline: 'notifications', last_read_id: 222)
    updated_at = Time.utc(2026, 3, 15, 12, 34, 56, 789_123)
    create_marker(user, timeline: 'notifications', last_read_id: 9_007_199_254_740_993, lock_version: 7, updated_at:)
    labels = queries { get browser_path, headers: headers }

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq('application/json')
    expect(response.headers['Cache-Control']).to include('private', 'no-store')
    expect(response.headers['Vary']).to include('Authorization')
    expect(response.parsed_body).to eq('notifications' => {
      'last_read_id' => '9007199254740993', 'version' => 7, 'updated_at' => '2026-03-15T12:34:56.789Z',
    })
    expect(labels.count('NativeMarkerQueries::Index')).to eq(1)
  end

  it 'returns an empty object, not a null key or the home marker, when notifications is absent', :aggregate_failures do
    create_marker(user, timeline: 'home', last_read_id: 111)
    create_marker(Fabricate(:user), timeline: 'notifications', last_read_id: 222)

    labels = queries { get browser_path, headers: headers }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq({})
    expect(labels.count('NativeMarkerQueries::Index')).to eq(1)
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
      labels = queries { get path, headers: request_headers }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.keys).to match_array(keys)
      expect(labels.count('NativeMarkerQueries::Index')).to eq(keys.empty? ? 0 : 1)
    end
  end

  it 'does not reuse the throttle snapshot after a same-request revoke clears the cache', :aggregate_failures do
    token
    bucket = "throttle_per_token_api:#{token.id}"
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
      count.call(key, period).tap do
        token.update_column(:revoked_at, Time.current) if key == bucket && token.revoked_at.nil?
      end
    end

    labels = queries { get browser_path, headers: headers }

    expect(token.reload.revoked_at).to be_present
    expect(response).to have_http_status(:unauthorized)
    expect(labels).not_to include('NativeMarkerQueries::Index')
  end

  it 'leaves POST on the existing versioned write path even with the captured query string', :aggregate_failures do
    create_marker(user, timeline: 'notifications', last_read_id: 10, lock_version: 7)

    labels = queries do
      post browser_path, headers: headers, params: { notifications: { last_read_id: '11' } }, as: :json
    end

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to match('notifications' => { 'last_read_id' => '11', 'version' => 8, 'updated_at' => be_present })
    expect(labels.grep(/NativeMarkerQueries::/)).to eq(%w(NativeMarkerQueries::Owned NativeMarkerQueries::Update))
    expect(marker_rows(user)).to eq([['notifications', 11, 8]])
  end
  def queries(&block)
    capture_notifications('sql.qsql', &block).filter_map { |event| event.payload[:label] }
  end
end
