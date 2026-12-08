# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Markers write', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:statuses'

  around do |example|
    DatabaseCleaner.cleaning { example.run }
  ensure
    Rails.application.load_seed
    Setting.registrations_mode = 'open'
  end

  before { Setting.registrations_mode = 'open' }

  let(:request_headers) { headers }
  let(:write_headers) { headers.merge('X-Qsql-Write' => '1') }
  let(:path) { '/api/v1/markers' }

  it 'updates owned timelines only and preserves version and timestamp for a no-op', :aggregate_failures do
    home = Fabricate(:marker, user:, timeline: 'home', last_read_id: 10, lock_version: 3)
    notifications = Fabricate(:marker, user:, timeline: 'notifications', last_read_id: 11, lock_version: 8)
    foreign = Fabricate(:marker, timeline: 'home', last_read_id: 10)
    untouched_at = notifications.reload.updated_at
    now = Time.utc(2026, 12, 1, 3, 4, 5, 123_000)

    travel_to now, with_usec: true do
      post path, headers: request_headers, as: :json, params: { notifications: { last_read_id: '11', lock_version: 50 }, home: { last_read_id: 9 }, unknown: { last_read_id: 5 } }
    end

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.keys).to eq(%w(home notifications))
    expect(response.parsed_body).to include(
      home: { last_read_id: '9', version: 4, updated_at: '2026-12-01T03:04:05.123Z' },
      notifications: include(last_read_id: '11', version: 8)
    )
    expect(home.reload).to have_attributes(last_read_id: 9, lock_version: 4, updated_at: now)
    expect(notifications.reload.updated_at).to eq(untouched_at)
    expect(foreign.reload.last_read_id).to eq(10)
  end

  it 'rolls back the first timeline when validation of the second fails', :aggregate_failures do
    home = Fabricate(:marker, user:, timeline: 'home', last_read_id: 10, lock_version: 3)
    Fabricate(:marker, user:, timeline: 'notifications', last_read_id: 11)

    post path, headers: request_headers, as: :json, params: { home: { last_read_id: 20 }, notifications: { last_read_id: nil } }

    expect(response).to have_http_status(:unprocessable_content)
    expect(home.reload).to have_attributes(last_read_id: 10, lock_version: 3)
  end

  it 'retains the create-then-update version when the timeline does not exist', :aggregate_failures do
    post path, headers: request_headers, params: { home: { last_read_id: '123' } }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(home: include(last_read_id: '123', version: 1))
  end

  def probe_marker_write(params)
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') do
      capture_notifications(/\A(?:native\.write_spike|sql\.qsql)\z/) { post path, headers: write_headers, params:, as: :json }
    end
  end

  it 'updates an existing marker through the normal versioned update and leaves a retry unchanged', :aggregate_failures do
    marker = Fabricate(:marker, user:, timeline: 'notifications', last_read_id: 100, lock_version: 5)
    now = Time.utc(2026, 12, 1, 3, 4, 5, 123_000)
    events = travel_to now, with_usec: true do
      probe_marker_write(notifications: { last_read_id: '123', lock_version: 0 })
    end

    expect(response).to have_http_status(:ok)
    expected = { notifications: { last_read_id: '123', version: 6, updated_at: '2026-12-01T03:04:05.123Z' } }
    expect(response.parsed_body.deep_symbolize_keys).to eq(expected)
    expect(marker.reload).to have_attributes(last_read_id: 123, lock_version: 6, updated_at: now)
    expect(events.filter_map { |event| event.payload[:label] }).to eq(['NativeMarkerWriteQueries::OwnedMarker'])
    expect(events.select { |event| event.name == 'native.write_spike' }.map(&:payload)).to eq([{ endpoint: :marker_update, path: :native, reason: :supported }])

    probe_marker_write(notifications: { last_read_id: '123' })
    expect(response.parsed_body.deep_symbolize_keys).to eq(expected)
    expect(marker.reload).to have_attributes(lock_version: 6, updated_at: now)
  end

  it 'keeps missing and multiple timelines on the stock path', :aggregate_failures do
    new_events = probe_marker_write(home: { last_read_id: 123 })
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(home: include(last_read_id: '123', version: 1))
    expect(new_events.map(&:payload)).to include(a_hash_including(endpoint: :marker_update, path: :stock))

    multi_events = probe_marker_write(notifications: { last_read_id: 999 }, home: { last_read_id: 234 })
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(home: include(version: 2), notifications: include(version: 1))
    expect(multi_events.map(&:payload)).to eq([{ endpoint: :marker_update, path: :stock, reason: :unsupported_shape }])
  end

  it 'returns 409 instead of overwriting a concurrent version', :aggregate_failures do
    marker = Fabricate(:marker, user:, timeline: 'home', last_read_id: 100, lock_version: 5)
    competing_update = lambda do |*args|
      next unless args.last[:label] == 'NativeMarkerWriteQueries::OwnedMarker'

      Thread.new { Marker.where(id: marker.id).update_all(last_read_id: 555) }.value
    end

    ActiveSupport::Notifications.subscribed(competing_update, 'sql.qsql') do
      probe_marker_write(home: { last_read_id: 123 })
    end

    expect(response).to have_http_status(:conflict)
    expect(response.parsed_body).to eq('error' => 'Conflict during update, please try again')
    expect(marker.reload).to have_attributes(last_read_id: 555, lock_version: 6)
  end
end
