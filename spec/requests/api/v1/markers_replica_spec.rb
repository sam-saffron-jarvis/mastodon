# frozen_string_literal: true

require 'rails_helper'

# Runs only when REPLICA_DB_* is configured (local harness: MARKER_REPLICA=1),
# because ApplicationRecord only connects the replica role at boot. The replica
# pool points at the same disposable database, so committed rows are visible on
# both connections; transactional tests would hide seeds from the reading lease.
RSpec.describe 'Markers connection routing', use_transactional_tests: false, clean_committed_records: true do
  include_context 'with API authentication', oauth_scopes: 'read:statuses write:statuses read:notifications'

  before do
    skip 'REPLICA_DB_* is not configured' unless DatabaseHelper.replica_enabled?

    Setting.registrations_mode = 'open'
  end

  def raw_connection_for(role)
    ApplicationRecord.connected_to(role: role, prevent_writes: role == :reading) do
      ApplicationRecord.lease_connection.raw_connection
    end
  end

  def connections_for(label, &block)
    seen = []
    subscriber = lambda do |_name, _start, _finish, _id, payload|
      seen << payload[:connection] if payload[:label] == label
    end
    ActiveSupport::Notifications.subscribed(subscriber, 'sql.qsql', &block)
    seen
  end

  it 'reads the index through the reading role' do
    create_marker(user, timeline: 'home', last_read_id: 42)
    reading = raw_connection_for(:reading)
    writing = raw_connection_for(:writing)

    connections = connections_for('NativeMarkerQueries::Index') do
      get '/api/v1/markers', headers: headers, params: { timeline: 'home' }
    end

    expect(response).to have_http_status(200)
    expect(response.parsed_body)
      .to match('home' => include('last_read_id' => '42'))
    expect(connections)
      .to eq([reading])
    expect(connections)
      .to_not include(writing)
  end

  it 'reads the notification marker through the reading role' do
    create_marker(user, timeline: 'notifications', last_read_id: 0)
    reading = raw_connection_for(:reading)

    connections = connections_for('NativeMarkerQueries::Notification') do
      get '/api/v1/notifications/unread_count', headers: headers
    end

    expect(response).to have_http_status(200)
    expect(connections)
      .to eq([reading])
  end

  it 'writes through the writing role and reads the stored value back' do
    create_marker(user, timeline: 'home', last_read_id: 1)
    writing = raw_connection_for(:writing)
    reading = raw_connection_for(:reading)

    write_connections = connections_for('NativeMarkerQueries::Owned') do
      post '/api/v1/markers', headers: headers, params: { home: { last_read_id: '2' } }, as: :json
    end
    expect(response).to have_http_status(200)

    index_connections = connections_for('NativeMarkerQueries::Index') do
      get '/api/v1/markers', headers: headers, params: { timeline: 'home' }
    end

    expect(response.parsed_body)
      .to match('home' => include('last_read_id' => '2', 'version' => 1))
    expect(write_connections)
      .to eq([writing])
    expect(index_connections)
      .to eq([reading])
  end
end
