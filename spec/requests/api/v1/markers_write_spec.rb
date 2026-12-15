# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Markers write', use_transactional_tests: false, clean_committed_records: true do
  include_context 'with API authentication', oauth_scopes: 'write:statuses'

  include_context 'with the standalone writer'

  before { Setting.registrations_mode = 'open' }

  let(:path) { '/api/v1/markers' }

  def post_markers(params)
    post path, headers: headers, params: params, as: :json
  end

  def stored_row(id)
    ApplicationRecord.connection.select_one(<<~SQL.squish)
      SELECT last_read_id, lock_version, created_at, updated_at FROM markers WHERE id = #{ApplicationRecord.connection.quote(id)}
    SQL
  end

  def insert_from_another_connection(timeline:, last_read_id: 1)
    Thread.new do
      ApplicationRecord.connection_pool.with_connection do |connection|
        connection.execute(<<~SQL.squish)
          INSERT INTO markers (user_id, timeline, last_read_id, lock_version, created_at, updated_at)
          VALUES (#{user.id}, #{connection.quote(timeline)}, #{last_read_id.to_i}, 0, now(), now())
        SQL
      end
    end.value
  end

  def capture_marker(path)
    labels = []
    transactions = []
    qsql = ActiveSupport::Notifications.subscribe('sql.qsql') do |*, payload|
      labels << payload[:label] if payload[:label].to_s.start_with?('NativeMarkerQueries::')
    end
    ar = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      transactions << payload[:sql] if payload[:name] == 'TRANSACTION'
    end
    post_markers(path)
    [labels, transactions]
  ensure
    ActiveSupport::Notifications.unsubscribe(qsql) if qsql
    ActiveSupport::Notifications.unsubscribe(ar) if ar
  end

  it 'uses one savepoint and three marker statements for a fresh insert', :aggregate_failures do
    labels, transactions = capture_marker(home: { last_read_id: '7' })

    expect(response).to have_http_status(200)
    expect(labels)
      .to eq(%w(NativeMarkerQueries::Owned NativeMarkerQueries::Insert NativeMarkerQueries::Update))
    expect(transactions)
      .to include(match(/SAVEPOINT/))
    expect(marker_rows(user))
      .to eq([['home', 7, 1]])
  end

  it 'uses two marker statements and no savepoint for a changed existing row', :aggregate_failures do
    create_marker(user, timeline: 'home', last_read_id: 1, lock_version: 0)

    labels, transactions = capture_marker(home: { last_read_id: '2' })

    expect(response).to have_http_status(200)
    expect(labels)
      .to eq(%w(NativeMarkerQueries::Owned NativeMarkerQueries::Update))
    expect(transactions)
      .to_not include(match(/SAVEPOINT/))
    expect(marker_rows(user))
      .to eq([['home', 2, 1]])
  end

  it 'performs one versioned update and preserves created_at', :aggregate_failures do
    created = Time.utc(2026, 1, 2, 3, 4, 5, 678_000)
    marker = create_marker(user, timeline: 'home', last_read_id: 10, lock_version: 3, created_at: created, updated_at: created)
    now = Time.utc(2026, 12, 1, 3, 4, 5, 123_000)

    travel_to now, with_usec: true do
      post_markers(home: { last_read_id: '20' })
    end

    expect(response).to have_http_status(200)
    expect(response.parsed_body)
      .to eq('home' => { 'last_read_id' => '20', 'version' => 4, 'updated_at' => '2026-12-01T03:04:05.123Z' })

    row = stored_row(marker.id)
    expect(row['last_read_id'].to_i).to eq(20)
    expect(row['lock_version'].to_i).to eq(4)
    expect(marker_time(row['created_at'])).to eq(created)
    expect(marker_time(row['updated_at'])).to eq(now)
  end

  it 'creates through the column defaults and then the same versioned update', :aggregate_failures do
    now = Time.utc(2026, 12, 1, 3, 4, 5, 123_000)

    travel_to now, with_usec: true do
      post_markers(home: { last_read_id: '123' })
    end

    expect(response).to have_http_status(200)
    expect(response.parsed_body)
      .to eq('home' => { 'last_read_id' => '123', 'version' => 1, 'updated_at' => '2026-12-01T03:04:05.123Z' })

    row = ApplicationRecord.connection.select_one("SELECT last_read_id, lock_version, created_at, updated_at FROM markers WHERE user_id = #{user.id}")
    expect(row['last_read_id'].to_i).to eq(123)
    expect(row['lock_version'].to_i).to eq(1)
    expect(marker_time(row['created_at'])).to eq(now)
    expect(marker_time(row['updated_at'])).to eq(now)
  end

  it 'leaves a no-op row and its retry version and timestamp unchanged', :aggregate_failures do
    marker = create_marker(user, timeline: 'notifications', last_read_id: 100, lock_version: 5,
                                 updated_at: Time.utc(2026, 1, 2, 3, 4, 5, 678_000))

    post_markers(notifications: { last_read_id: '100' })
    expect(response).to have_http_status(200)
    expect(response.parsed_body)
      .to eq('notifications' => { 'last_read_id' => '100', 'version' => 5, 'updated_at' => '2026-01-02T03:04:05.678Z' })

    post_markers(notifications: { last_read_id: '100' })
    expect(response.parsed_body)
      .to eq('notifications' => { 'last_read_id' => '100', 'version' => 5, 'updated_at' => '2026-01-02T03:04:05.678Z' })

    row = stored_row(marker.id)
    expect(row['last_read_id'].to_i).to eq(100)
    expect(row['lock_version'].to_i).to eq(5)
    expect(marker_time(row['updated_at'])).to eq(Time.utc(2026, 1, 2, 3, 4, 5, 678_000))
  end

  it 'updates only the owned timelines', :aggregate_failures do
    home = create_marker(user, timeline: 'home', last_read_id: 10, lock_version: 3)
    notifications = create_marker(user, timeline: 'notifications', last_read_id: 11, lock_version: 8)
    foreign = create_marker(Fabricate(:user), timeline: 'home', last_read_id: 10)

    post_markers(notifications: { last_read_id: '11' }, home: { last_read_id: '9' }, unknown: { last_read_id: '5' })

    expect(response).to have_http_status(200)
    expect(response.parsed_body.keys)
      .to eq(%w(home notifications))
    expect(stored_row(home.id).values_at('last_read_id', 'lock_version').map(&:to_i))
      .to eq([9, 4])
    expect(stored_row(notifications.id).values_at('last_read_id', 'lock_version').map(&:to_i))
      .to eq([11, 8])
    expect(stored_row(foreign.id).values_at('last_read_id', 'lock_version').map(&:to_i))
      .to eq([10, 0])
  end

  it 'rolls back the first timeline when a later timeline fails validation', :aggregate_failures do
    home = create_marker(user, timeline: 'home', last_read_id: 10, lock_version: 3)
    create_marker(user, timeline: 'notifications', last_read_id: 11)

    post_markers(home: { last_read_id: '20' }, notifications: { last_read_id: nil })

    expect(response).to have_http_status(422)
    expect(response.parsed_body)
      .to eq('error' => "Validation failed: Last read can't be blank")
    expect(stored_row(home.id).values_at('last_read_id', 'lock_version').map(&:to_i))
      .to eq([10, 3])
    expect(marker_rows(user))
      .to eq([['home', 10, 3], ['notifications', 11, 0]])
  end

  it 'returns 409 instead of overwriting a concurrent version', :aggregate_failures do
    marker = create_marker(user, timeline: 'home', last_read_id: 100, lock_version: 5)
    competing = lambda do |*, payload|
      next unless payload[:label] == 'NativeMarkerQueries::Owned'

      Thread.new do
        ApplicationRecord.connection_pool.with_connection do |connection|
          connection.execute("UPDATE markers SET last_read_id = 555, lock_version = lock_version + 1 WHERE id = #{marker.id}")
        end
      end.value
    end

    ActiveSupport::Notifications.subscribed(competing, 'sql.qsql') do
      post_markers(home: { last_read_id: '123' })
    end

    expect(response).to have_http_status(409)
    expect(response.parsed_body)
      .to eq('error' => 'Conflict during update, please try again')
    expect(stored_row(marker.id).values_at('last_read_id', 'lock_version').map(&:to_i))
      .to eq([555, 6])
  end

  it 'rolls back an earlier sibling when a later timeline loses the version race', :aggregate_failures do
    home = create_marker(user, timeline: 'home', last_read_id: 10, lock_version: 3)
    notifications = create_marker(user, timeline: 'notifications', last_read_id: 11, lock_version: 8)
    lookups = 0
    competing = lambda do |*, payload|
      next unless payload[:label] == 'NativeMarkerQueries::Owned'

      lookups += 1
      next if lookups == 1

      Thread.new do
        ApplicationRecord.connection_pool.with_connection do |connection|
          connection.execute("UPDATE markers SET lock_version = lock_version + 1 WHERE id = #{notifications.id}")
        end
      end.value
    end

    ActiveSupport::Notifications.subscribed(competing, 'sql.qsql') do
      post_markers(home: { last_read_id: '20' }, notifications: { last_read_id: '21' })
    end

    expect(response).to have_http_status(409)
    expect(stored_row(home.id).values_at('last_read_id', 'lock_version').map(&:to_i))
      .to eq([10, 3])
    expect(stored_row(notifications.id).values_at('last_read_id', 'lock_version').map(&:to_i))
      .to eq([11, 9])
  end

  it 'retries the lookup under a row lock when another insert wins the unique index', :aggregate_failures do
    lookups = []
    transactions = []
    subscribing = lambda do |*, payload|
      transactions << payload[:sql] if payload[:name] == 'TRANSACTION'
      next unless payload[:label].to_s.start_with?('NativeMarkerQueries::')

      lookups << payload[:label]

      insert_from_another_connection(timeline: 'home') if payload[:label] == 'NativeMarkerQueries::Owned'
    end
    sequence_before = markers_sequence

    ActiveSupport::Notifications.subscribed(subscribing, 'sql.active_record') do
      ActiveSupport::Notifications.subscribed(subscribing, 'sql.qsql') do
        post_markers(home: { last_read_id: '8' })
      end
    end

    expect(response).to have_http_status(200)
    expect(response.parsed_body)
      .to match('home' => { 'last_read_id' => '8', 'version' => 1, 'updated_at' => be_present })
    expect(marker_rows(user))
      .to eq([['home', 8, 1]])
    expect(lookups)
      .to eq(%w(NativeMarkerQueries::Owned NativeMarkerQueries::Insert
                NativeMarkerQueries::LockedOwned NativeMarkerQueries::Update))
    expect(transactions)
      .to include(match(/SAVEPOINT/))
    expect(markers_sequence - sequence_before)
      .to eq(2)
  end

  it 'uses the standalone writer for the insert-race lock, update, and all-or-nothing rollback', :aggregate_failures do
    owner = user
    foreign = create_marker(Fabricate(:user), timeline: 'home', last_read_id: 99)
    raced = false
    concurrent_insert = lambda do |*, payload|
      next if raced || payload[:label] != 'NativeMarkerQueries::Owned'

      raced = true
      insert_from_another_connection(timeline: 'home')
    end

    events = capture_notifications('sql.qsql') do
      ActiveSupport::Notifications.subscribed(concurrent_insert, 'sql.qsql') do
        with_standalone_writer do
          markers = NativeMarker.update(owner, 'home' => { last_read_id: 8 })
          expect(markers.fetch('home')).to have_attributes(last_read_id: 8, lock_version: 1)
        end
      end
    end
    expect(events.filter_map { |event| event.payload[:label] }).to include('NativeMarkerQueries::Insert', 'NativeMarkerQueries::LockedOwned', 'NativeMarkerQueries::Update')

    with_standalone_writer do
      expect { NativeMarker.update(owner, 'home' => { last_read_id: 9 }, 'notifications' => { last_read_id: nil }) }
        .to raise_error(Mastodon::Persistence::RecordInvalid)
    end
    expect(marker_rows(owner)).to eq([['home', 8, 1]])
    expect(stored_row(foreign.id).values_at('last_read_id', 'lock_version').map(&:to_i)).to eq([99, 0])
  end

  it 'keeps the earlier timeline when a second timeline retries its unique insert', :aggregate_failures do
    create_marker(user, timeline: 'home', last_read_id: 1)
    sequence_before = markers_sequence
    lookups = 0
    subscribing = lambda do |*, payload|
      next unless payload[:label] == 'NativeMarkerQueries::Owned'

      lookups += 1
      insert_from_another_connection(timeline: 'notifications') if lookups == 2
    end

    ActiveSupport::Notifications.subscribed(subscribing, 'sql.qsql') do
      post_markers(home: { last_read_id: 5 }, notifications: { last_read_id: 9 })
    end

    expect(response).to have_http_status(200)
    expect(response.parsed_body.keys).to eq(%w(home notifications))
    expect(marker_rows(user)).to eq([['home', 5, 1], ['notifications', 9, 1]])
    expect(markers_sequence - sequence_before).to eq(2)
  end

  it 'rejects empty and nonempty permitted JSON arrays after a fresh insert', :aggregate_failures do
    sequence_before = markers_sequence

    expect { post_markers(home: []) }.to raise_error(ArgumentError, /must pass a hash/)
    expect { post_markers(home: [{ last_read_id: 5 }]) }.to raise_error(ArgumentError, /must pass a hash/)

    expect(marker_rows(user)).to eq([])
    expect(markers_sequence - sequence_before).to eq(2)
  end

  it 'rejects a form array without writing an existing marker', :aggregate_failures do
    create_marker(user, timeline: 'home', last_read_id: 1)
    sequence_before = markers_sequence

    expect { post path, headers: headers.merge('CONTENT_TYPE' => 'application/x-www-form-urlencoded'), params: 'home[]=x' }
      .to raise_error(ArgumentError, /must pass a hash/)
    expect(marker_rows(user)).to eq([['home', 1, 0]])
    expect(markers_sequence - sequence_before).to eq(0)
  end

  it 'rejects numbered form attributes and rolls back the earlier timeline', :aggregate_failures do
    create_marker(user, timeline: 'home', last_read_id: 1)
    sequence_before = markers_sequence

    expect do
      post path, headers: headers.merge('CONTENT_TYPE' => 'application/x-www-form-urlencoded'),
                 params: 'home[last_read_id]=2&notifications[0][last_read_id]=5'
    end.to raise_error(ActiveModel::UnknownAttributeError, /unknown attribute '0'/)
    expect(marker_rows(user)).to eq([['home', 1, 0]])
    expect(markers_sequence - sequence_before).to eq(1)
  end

  it 'truncates SQL timestamps to six digits like the stock column', :aggregate_failures do
    t = Time.iso8601('2026-03-15T12:34:56.456999600Z')

    travel_to(t, with_usec: true) do
      post_markers(home: { last_read_id: 0 })
      expect(response.parsed_body.dig('home', 'updated_at')).to eq('2026-03-15T12:34:56.456Z')
      post_markers(home: { last_read_id: 1 })
      expect(response.parsed_body.dig('home', 'updated_at')).to eq('2026-03-15T12:34:56.456Z')
    end

    id = ApplicationRecord.connection.select_value('SELECT id FROM markers')
    row = stored_row(id)
    expect(marker_time(row.fetch('created_at'))).to eq(t.floor(6))
    expect(marker_time(row.fetch('updated_at'))).to eq(t.floor(6))
  end

  it 'burns one sequence value for a fresh timeline whose change fails validation', :aggregate_failures do
    sequence_before = markers_sequence

    post_markers(home: { last_read_id: '' })

    expect(response).to have_http_status(422)
    expect(response.parsed_body)
      .to eq('error' => "Validation failed: Last read can't be blank")
    expect(marker_rows(user))
      .to eq([])
    expect(markers_sequence - sequence_before)
      .to eq(1)
  end

  it 'burns one sequence value before the bigint range error', :aggregate_failures do
    sequence_before = markers_sequence

    expect { post_markers(home: { last_read_id: 2**63 }) }
      .to raise_error(ActiveModel::RangeError)

    expect(marker_rows(user))
      .to eq([])
    expect(markers_sequence - sequence_before)
      .to eq(1)
  end

  it 'burns a sequence value per fresh timeline in a rolled-back multi-timeline request', :aggregate_failures do
    sequence_before = markers_sequence

    post_markers(home: { last_read_id: '5' }, notifications: { last_read_id: nil })

    expect(response).to have_http_status(422)
    expect(marker_rows(user))
      .to eq([])
    expect(markers_sequence - sequence_before)
      .to eq(2)
  end

  it 'burns no sequence value for an invalid change on an existing row', :aggregate_failures do
    marker = create_marker(user, timeline: 'home', last_read_id: 10, lock_version: 3)
    sequence_before = markers_sequence

    post_markers(home: { last_read_id: nil })

    expect(response).to have_http_status(422)
    expect(stored_row(marker.id).values_at('last_read_id', 'lock_version').map(&:to_i))
      .to eq([10, 3])
    expect(markers_sequence - sequence_before)
      .to eq(0)
  end

  it 'burns one sequence value for a valid fresh marker and none for its no-op retry', :aggregate_failures do
    sequence_before = markers_sequence

    post_markers(notifications: { last_read_id: '7' })
    expect(response).to have_http_status(200)
    expect(markers_sequence - sequence_before)
      .to eq(1)

    sequence_before = markers_sequence
    post_markers(notifications: { last_read_id: '7' })
    expect(response).to have_http_status(200)
    expect(markers_sequence - sequence_before)
      .to eq(0)
  end

  it 'joins a transaction the caller opened and rolls back with it', :aggregate_failures do
    ApplicationRecord.transaction do
      post_markers(home: { last_read_id: '7' })

      expect(response).to have_http_status(200)
      expect(marker_rows(user))
        .to eq([['home', 7, 1]])

      raise ActiveRecord::Rollback
    end

    expect(marker_rows(user))
      .to eq([])
  end

  it 'rolls back with the caller savepoint only', :aggregate_failures do
    create_marker(user, timeline: 'notifications', last_read_id: 1, lock_version: 4)

    ApplicationRecord.transaction do
      ApplicationRecord.transaction(requires_new: true) do
        post_markers(notifications: { last_read_id: '9' })

        expect(marker_rows(user))
          .to eq([['notifications', 9, 5]])

        raise ActiveRecord::Rollback
      end
    end

    expect(response).to have_http_status(200)
    expect(marker_rows(user))
      .to eq([['notifications', 1, 4]])
  end
end
