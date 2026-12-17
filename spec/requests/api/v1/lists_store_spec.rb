# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Lists native store endpoints', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:lists write:lists'

  before { Setting.registrations_mode = 'open' }

  def statements(&block)
    capture_notifications(/\A(?:sql\.qsql|sql\.active_record)\z/, &block).filter_map do |event|
      next event.payload[:label] if event.name == 'sql.qsql'
      next unless event.name == 'sql.active_record' && event.payload[:name] == 'TRANSACTION'

      event.payload[:sql].start_with?('BEGIN') ? 'BEGIN' : 'COMMIT'
    end
  end

  describe 'POST /api/v1/lists' do
    it 'inserts through qsql and renders the stock representation', :aggregate_failures do
      events = capture_notifications('sql.qsql') do
        post '/api/v1/lists', headers: headers, params: { title: 'Café', replies_policy: 'none', exclusive: 'true' }
      end

      list = Lists::List.owned(user.account.id).sole
      expect(response).to have_http_status(200)
      expect(response.parsed_body).to eq('id' => list.id.to_s, 'title' => 'Café', 'replies_policy' => 'none', 'exclusive' => true)
      expect(events.map { |event| event.payload[:label] }).to include('ListQueries::InsertList')
    end

    it 'keeps invalid input out of the database with the stock message', :aggregate_failures do
      events = capture_notifications('sql.qsql') do
        post '/api/v1/lists', headers: headers, params: { title: '', replies_policy: 'invalid' }
      end

      expect(response).to have_http_status(422)
      expect(response.parsed_body['error']).to include('Replies policy is not included in the list')
      expect(Lists::List.owned(user.account.id)).to be_empty
      expect(events.map { |event| event.payload[:label] }).to_not include('ListQueries::InsertList')
    end
  end

  describe 'PUT /api/v1/lists/:id' do
    it 'updates only the supplied changed field', :aggregate_failures do
      list = Lists::List.create!(user.account, title: 'before', replies_policy: :followed, exclusive: true)

      events = capture_notifications('sql.qsql') do
        put "/api/v1/lists/#{list.id}", headers: headers, params: { title: 'after' }
      end

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to eq('id' => list.id.to_s, 'title' => 'after', 'replies_policy' => 'followed', 'exclusive' => true)
      expect(events.map { |event| event.payload[:label] }).to include('ListQueries::UpdateList[title]')
    end

    it 'leaves the timestamp alone for unchanged attributes', :aggregate_failures do
      list = Lists::List.create!(user.account, title: 'same')
      before = Lists::List.find_owned!(user.account.id, list.id).updated_at

      events = capture_notifications(/\A(?:sql\.qsql|sql\.active_record)\z/) do
        patch "/api/v1/lists/#{list.id}", headers: headers, params: { title: 'same' }
      end

      expect(response).to have_http_status(200)
      expect(Lists::List.find_owned!(user.account.id, list.id).updated_at).to eq(before)
      expect(events).to_not include(have_attributes(payload: a_hash_including(label: a_string_starting_with('ListQueries::UpdateList'))))
      expect(events).to_not include(have_attributes(payload: a_hash_including(name: 'Account Exists?')))
    end
  end

  describe 'DELETE /api/v1/lists/:id' do
    it 'locks, cleans the feed, deletes the empty list and commits', :aggregate_failures do
      list = Lists::List.create!(user.account, title: 'empty')
      feed = FeedManager.instance
      feed_key = feed.key(:list, list.id)
      reblog_key = feed.key(:list, list.id, 'reblogs')
      redis.zadd(feed_key, 2, '2')
      redis.zadd(reblog_key, 2, '1')
      allow(feed).to receive(:clean_feeds!).and_call_original

      events = statements { delete "/api/v1/lists/#{list.id}", headers: headers }

      expect(response).to have_http_status(200)
      expect(ListQueries.db { |db| ListQueries::OwnedById.call(db, account_id: user.account.id, id: list.id) }).to be_nil
      expect(redis.exists(feed_key, reblog_key)).to eq(0)
      expect(feed).to have_received(:clean_feeds!).with(:list, [list.id]).once
      expect_list_delete_statements(events)
    end

    it 'deletes every membership in the owned list without loading members or enqueueing jobs', :aggregate_failures do
      list = Lists::List.create!(user.account, title: 'populated')
      other = Lists::List.create!(user.account, title: 'keep')
      member = Fabricate(:account)
      user.account.follow!(member)
      list.add_members!([user.account, member])
      other.add_members!(member)

      events = statements { delete "/api/v1/lists/#{list.id}", headers: headers }

      expect(response).to have_http_status(200)
      expect(Lists::Membership.for_list(list.id)).to be_empty
      expect(other.member_account_ids).to eq([member.id])
      expect(MergeWorker).to_not have_enqueued_sidekiq_job(member.id, list.id, 'list')
      expect(UnmergeWorker).to_not have_enqueued_sidekiq_job(member.id, list.id, 'list')
      expect_list_delete_statements(events)
    end

    it 'returns the stock not found body for missing and foreign lists', :aggregate_failures do
      foreign = Lists::List.create!(Fabricate(:account), title: 'foreign')

      [foreign.id, -1].each do |id|
        events = statements { delete "/api/v1/lists/#{id}", headers: headers }

        expect(response).to have_http_status(404)
        expect(response.parsed_body).to eq('error' => 'Record not found')
        expect(events).to include('BEGIN', 'ListQueries::LockOwnedId')
        expect(events).to_not include('ListQueries::DeleteList')
      end

      expect(Lists::List.find!(foreign.id)).to be_present
    end

    it 'rolls back without deleting rows when feed cleanup fails', :aggregate_failures do
      list = Lists::List.create!(user.account, title: 'feed failure')
      membership = Lists::Membership.create!(list:, account: user.account)
      feed = FeedManager.instance
      allow(feed).to receive(:clean_feeds!).with(:list, [list.id]).and_raise(ActiveRecord::RecordInvalid.new(Lists::List.new))

      events = statements { delete "/api/v1/lists/#{list.id}", headers: headers }

      expect(response).to have_http_status(422)
      expect(Lists::List.find_owned!(user.account.id, list.id)).to be_present
      expect(Lists::Membership.exists?(id: membership.id)).to be(true)
      expect(events).to_not include('ListQueries::DeleteList')
    end

    it 'never reports success when the transaction swallowed an explicit rollback', :aggregate_failures do
      list = Lists::List.create!(user.account, title: 'rollback')
      feed = FeedManager.instance
      allow(feed).to receive(:clean_feeds!).with(:list, [list.id]).and_raise(ActiveRecord::Rollback)

      expect { delete "/api/v1/lists/#{list.id}", headers: headers }
        .to raise_error(ActiveRecord::RecordNotDestroyed, 'List deletion did not complete')
      expect(Lists::List.find_owned!(user.account.id, list.id)).to be_present
      expect(feed).to have_received(:clean_feeds!).with(:list, [list.id]).once
    end

    it 'joins a caller transaction and leaves the row and membership on rollback', :aggregate_failures do
      list = Lists::List.create!(user.account, title: 'nested destroy')
      membership = Lists::Membership.create!(list:, account: user.account)

      ApplicationRecord.transaction do
        list.destroy!

        expect(Lists::List.exists?(id: list.id)).to be(false)
        expect(Lists::Membership.exists?(id: membership.id)).to be(false)
        raise ActiveRecord::Rollback
      end

      expect(Lists::List.exists?(id: list.id)).to be(true)
      expect(Lists::Membership.exists?(id: membership.id)).to be(true)
    end

    it 'deletes a membership whose insert commits while the list lock waits', :aggregate_failures do
      list = Lists::List.create!(user.account, title: 'race')

      membership = insert_member_during_lock(list) do
        delete "/api/v1/lists/#{list.id}", headers: headers
      end

      expect(response).to have_http_status(200)
      expect(ListQueries.db { |db| ListQueries::OwnedById.call(db, account_id: user.account.id, id: list.id) }).to be_nil
      expect(Lists::Membership.exists?(id: membership.id)).to be(false)
    end

    def expect_list_delete_statements(events)
      expect(events).to include('BEGIN', 'COMMIT')
      expect(events.grep(/\AListQueries::/)).to eq(%w(ListQueries::LockOwnedId ListQueries::DeleteList))
    end

    def insert_member_during_lock(list)
      request_pid = ApplicationRecord.lease_connection.raw_connection.backend_pid
      inserted = Queue.new

      inserter = Thread.new do
        ApplicationRecord.connection_pool.with_connection do |writer|
          writer.transaction do
            membership = Lists::Membership.create!(list:, account: list.account)
            inserted << true
            writer_pid = writer.raw_connection.backend_pid
            Timeout.timeout(5) do
              sleep 0.01 until writer.select_value("SELECT #{writer_pid} = ANY(pg_blocking_pids(#{request_pid}))")
            end
            membership
          end
        end
      end

      Timeout.timeout(5) { inserted.pop }
      [yield, inserter.value].last
    ensure
      inserter&.kill&.join
    end
  end
end
