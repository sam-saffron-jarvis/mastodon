# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native list writes', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:lists'

  around do |example|
    DatabaseCleaner.cleaning { example.run }
  ensure
    Rails.application.load_seed
    Setting.registrations_mode = 'open'
  end

  before { Setting.registrations_mode = 'open' }

  def probe_list_write(opt_in: '1')
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: opt_in) do
      capture_notifications(/\A(?:native\.write_spike|sql\.qsql)\z/) { yield }
    end
  end

  def expect_list_write(events, endpoint, query)
    expect(events.select { |event| event.name == 'native.write_spike' }.map(&:payload))
      .to eq([{ endpoint: endpoint, path: :native, reason: :supported }])
    expect(events.filter_map { |event| event.payload[:label] }).to include(a_string_starting_with("NativeListWriteQueries::#{query}"))
  end

  let(:write_headers) { headers.merge('X-Qsql-Write' => '1') }

  it 'creates a list with the stock attributes and representation', :aggregate_failures do
    events = probe_list_write do
      post '/api/v1/lists', headers: write_headers, params: { title: 'Café', replies_policy: 'none', exclusive: 'true' }
    end

    list = user.account.owned_lists.sole
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq('id' => list.id.to_s, 'title' => 'Café', 'replies_policy' => 'none', 'exclusive' => true)
    expect_list_write(events, :list_create, 'InsertList')
  end

  it 'updates only the supplied changed field on the owned list', :aggregate_failures do
    list = Fabricate(:list, account: user.account, replies_policy: :followed, exclusive: true)
    events = probe_list_write do
      put "/api/v1/lists/#{list.id}", headers: write_headers, params: { title: 'Changed' }
    end

    expect(response).to have_http_status(:ok)
    expect(list.reload.attributes.symbolize_keys).to include(title: 'Changed', replies_policy: 'followed', exclusive: true)
    expect(response.parsed_body).to eq('id' => list.id.to_s, 'title' => 'Changed', 'replies_policy' => 'followed', 'exclusive' => true)
    expect_list_write(events, :list_update, 'UpdateList')
  end

  def probe_list_delete(list_id, request_headers: write_headers)
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') do
      capture_notifications(/\A(?:native\.write_spike|sql\.(?:qsql|active_record))\z/) do
        delete "/api/v1/lists/#{list_id}", headers: request_headers
      end
    end
  end

  def list_delete_statements(events)
    connection = ApplicationRecord.lease_connection
    statements = events.filter_map do |event|
      next event.payload[:label] if event.name == 'sql.qsql'
      next unless event.name == 'sql.active_record' && event.payload[:connection].equal?(connection)

      sql, name = event.payload.values_at(:sql, :name)
      next if name == 'SCHEMA'
      next sql.sub(/\ABEGIN.*\z/, 'BEGIN') if name == 'TRANSACTION'
      next unless sql.match?(/"(?:list_accounts|lists)"/)

      sql.end_with?('FOR UPDATE') ? "#{name} FOR UPDATE" : name
    end
    # Ignore authentication transactions, but keep the boundary before the first list lookup.
    first_lookup = statements.index { |statement| statement.start_with?('List Load') }
    first_lookup ? statements.drop([first_lookup - 1, 0].max) : statements
  end

  it 'deletes an empty locked list natively and runs the stock feed cleanup', :aggregate_failures do
    list = Fabricate(:list, account: user.account)
    feed = FeedManager.instance
    feed_key, reblog_key, extra_reblogs_key = [nil, 'reblogs', 'reblogs:1'].map { |subtype| feed.key(:list, list.id, subtype) }
    redis.zadd(feed_key, 2, '2')
    redis.zadd(reblog_key, 2, '1')
    redis.sadd(extra_reblogs_key, '3')
    allow(feed).to receive(:clean_feeds!).and_call_original
    events = probe_list_delete(list.id)

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to eq({})
    expect(List.exists?(list.id)).to be(false)
    expect(redis.exists(feed_key, reblog_key, extra_reblogs_key)).to eq(0)
    expect(feed).to have_received(:clean_feeds!).with(:list, [list.id]).once
    expect_list_write(events, :list_delete, 'DeleteList')
    expect(list_delete_statements(events)).to eq(['BEGIN', 'List Load FOR UPDATE', 'ListAccount Load', 'NativeListWriteQueries::DeleteList', 'COMMIT'])
  end

  it 'locks and loads a populated list once, then uses Rails dependent destroys in the same transaction', :aggregate_failures do
    list = Fabricate(:list, account: user.account)
    member = Fabricate(:account)
    user.account.follow!(member)
    membership = ListAccount.create!(list:, account: member)

    events = probe_list_delete(list.id)

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to eq({})
    expect(List.exists?(list.id)).to be(false)
    expect(ListAccount.exists?(membership.id)).to be(false)
    expect(MergeWorker).to_not have_enqueued_sidekiq_job(member.id, list.id, 'list')
    expect(UnmergeWorker).to_not have_enqueued_sidekiq_job(member.id, list.id, 'list')
    expect(events.map(&:payload)).to include(endpoint: :list_delete, path: :native, reason: :supported)
    expect(list_delete_statements(events)).to eq(['BEGIN', 'List Load FOR UPDATE', 'ListAccount Load', 'ListAccount Destroy', 'List Destroy', 'COMMIT'])
  end

  it 'returns the stock 404 for missing and foreign lists', :aggregate_failures do
    foreign = Fabricate(:list)

    [foreign.id, -1].each do |id|
      events = probe_list_delete(id)

      expect(response).to have_http_status(404)
      expect(response.parsed_body).to eq('error' => 'Record not found')
      expect(list_delete_statements(events)).to eq(['BEGIN', 'List Load FOR UPDATE', 'ROLLBACK'])
    end

    expect(List.exists?(foreign.id)).to be(true)
  end

  it 'rolls back dependent destroys without retrying when feed cleanup fails', :aggregate_failures do
    list = Fabricate(:list, account: user.account)
    membership = ListAccount.create!(list:, account: user.account)
    feed = FeedManager.instance
    allow(feed).to receive(:clean_feeds!).with(:list, [list.id]).and_raise(ActiveRecord::RecordInvalid.new(list))

    events = probe_list_delete(list.id)

    expect(response).to have_http_status(422)
    expect(List.exists?(list.id)).to be(true)
    expect(ListAccount.exists?(membership.id)).to be(true)
    expect(feed).to have_received(:clean_feeds!).with(:list, [list.id]).once
    expect(list_delete_statements(events)).to eq(['BEGIN', 'List Load FOR UPDATE', 'ListAccount Load', 'ListAccount Destroy', 'ROLLBACK'])
  end

  it 'does not replay an empty list delete after an explicit transaction rollback', :aggregate_failures do
    list = Fabricate(:list, account: user.account)
    feed = FeedManager.instance
    allow(feed).to receive(:clean_feeds!).with(:list, [list.id]).and_raise(ActiveRecord::Rollback)

    expect { probe_list_delete(list.id) }.to raise_error(ActiveRecord::RecordNotDestroyed, 'List deletion did not complete')
    expect(List.exists?(list.id)).to be(true)
    expect(feed).to have_received(:clean_feeds!).with(:list, [list.id]).once
  end

  it 'destroys a membership through Rails when its insert commits while the list lock waits', :aggregate_failures do
    list = Fabricate(:list, account: user.account)
    request_headers = write_headers

    events, membership = insert_list_member_during_lock(list) do
      probe_list_delete(list.id, request_headers:)
    end

    expect(response).to have_http_status(200)
    expect(List.exists?(list.id)).to be(false)
    expect(ListAccount.exists?(membership.id)).to be(false)
    expect(list_delete_statements(events)).to eq(['BEGIN', 'List Load FOR UPDATE', 'ListAccount Load', 'ListAccount Destroy', 'List Destroy', 'COMMIT'])
  end

  def insert_list_member_during_lock(list)
    request_pid = ApplicationRecord.lease_connection.raw_connection.backend_pid
    inserted = Queue.new

    inserter = Thread.new do
      ApplicationRecord.connection_pool.with_connection do |writer|
        writer.transaction do
          membership = ListAccount.create!(list:, account: list.account)
          inserted << true
          # Commit only after FOR UPDATE has started waiting for the insert's FK lock.
          writer_pid = writer.raw_connection.backend_pid
          Timeout.timeout(5) do
            sleep 0.01 until writer.select_value("SELECT #{writer_pid} = ANY(pg_blocking_pids(#{request_pid}))")
          end
          membership
        end
      end
    end

    Timeout.timeout(5) { inserted.pop }
    [yield, inserter.value]
  ensure
    inserter&.kill&.join
  end

  it 'leaves the timestamp alone for unchanged list attributes', :aggregate_failures do
    list = Fabricate(:list, account: user.account, updated_at: 1.day.ago)

    events = probe_list_write do
      expect do
        patch "/api/v1/lists/#{list.id}", headers: write_headers, params: { title: list.title }
      end.to_not change { list.reload.updated_at }
    end

    expect(response).to have_http_status(:ok)
    expect(events.map(&:payload)).to include(a_hash_including(endpoint: :list_update, path: :stock))
  end

  it 'keeps invalid input on Rails even when opted in', :aggregate_failures do
    events = probe_list_write do
      post '/api/v1/lists', headers: write_headers, params: { title: '', replies_policy: 'invalid' }
    end

    expect(response).to have_http_status(422)
    expect(user.account.owned_lists).to be_empty
    expect(events.map(&:payload)).to include(a_hash_including(endpoint: :list_create, path: :stock))
    expect(events.map { |event| event.payload[:label] }).to_not include('NativeListWriteQueries::InsertList')
  end

  it 'does not probe without the environment flag', :aggregate_failures do
    events = probe_list_write(opt_in: nil) { post '/api/v1/lists', headers: write_headers, params: { title: 'Stock' } }

    expect(response).to have_http_status(:ok)
    expect(events.map(&:name)).to_not include('native.write_spike')
  end

  it 'does not probe without the header', :aggregate_failures do
    events = probe_list_write { post '/api/v1/lists', headers: headers, params: { title: 'Stock' } }

    expect(response).to have_http_status(:ok)
    expect(events.map(&:name)).to_not include('native.write_spike')
  end
end
