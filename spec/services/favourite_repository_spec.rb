# frozen_string_literal: true

require 'rails_helper'
require 'timeout'

RSpec.describe FavouriteRepository do
  let(:account) { Fabricate(:account) }

  context 'when status is a reblog' do
    let(:reblog) { Fabricate(:status, reblog: nil) }
    let(:status) { Fabricate(:status, reblog: reblog) }

    it 'invalidates if the reblogged status is already a favourite' do
      described_class.create!(account: account, status: reblog)
      expect { described_class.create!(account: account, status: status) }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it 'replaces status with the reblogged one if it is a reblog' do
      favourite = described_class.create!(account: account, status: status)
      expect(favourite.status).to eq reblog
    end
  end

  context 'when status is not a reblog' do
    let(:status) { Fabricate(:status, reblog: nil) }

    it 'saves with the specified status' do
      favourite = described_class.create!(account: account, status: status)
      expect(favourite.status).to eq status
    end
  end

  it 'indexes local favouriters and bookmarkers of a remote status, both individually and in the bulk scope' do
    remote = Fabricate(:remote_account)
    status = Fabricate(:status, account: remote)
    Fabricate(:favourite, status: status, account: remote)
    Fabricate(:favourite, status: status, account: account)

    bookmarker = Fabricate(:account)
    BookmarkRepository.create_or_find!(account: bookmarker, status: status)

    expect(status.reload.searchable_by).to eq([account.id, bookmarker.id])
    expect(StatusSearchSource.private_documents(ids: [status.id]).sole.searchable_by).to eq([account.id, bookmarker.id])
  end

  it 'removes the notification and decrements the count when the actor is destroyed' do
    status = Fabricate(:status)
    favourite = Fabricate(:favourite, account: account, status: status)
    notification = Fabricate(:notification, type: :favourite, activity: favourite, account: status.account)

    account.destroy!

    expect(Notifications.exists?(notification.id)).to be false
    expect(described_class.fetch_entry(favourite.id)).to be_nil
    expect(status.reload.favourites_count).to eq(0)
  end

  context 'with committed writes', :clean_committed_records, use_transactional_tests: false do
    def concurrent(*operations)
      ready = Queue.new
      go = Queue.new
      threads = operations.map do |operation|
        Thread.new do
          ApplicationRecord.with_connection do
            ready << true
            go.pop
            operation.call
          end
        end
      end
      threads.size.times { ready.pop }
      threads.size.times { go << true }
      threads.map(&:value)
    end

    # The held transaction makes the writer use a snapshot that cannot see its changes.
    def with_waiting_writer(writer)
      started = Queue.new
      contender = nil
      result = ApplicationRecord.with_connection do |connection|
        connection.transaction do
          after_wait = yield(connection)
          contender = Thread.new do
            Thread.current.report_on_exception = false
            ApplicationRecord.with_connection do |other|
              started << other.raw_connection.backend_pid
              writer.call
            end
          end
          Timeout.timeout(5) do
            pid = started.pop
            sleep 0.005 while connection.select_value("SELECT cardinality(pg_blocking_pids(#{pid}))").zero?
          end
          after_wait&.call
        end
      end
      [result, contender.value]
    ensure
      contender&.join
    end

    it 'keeps both increments when two actors race to create the first stat row' do
      status = Fabricate(:status)
      follower = Fabricate(:account)
      writer = -> { described_class.create!(account: follower, status: Status.find(status.id)) }

      with_waiting_writer(writer) do
        described_class.create!(account: account, status: status)
        nil
      end

      expect(status.reload.favourites_count).to eq(2)
      expect(described_class.count_for(status.id)).to eq(2)
    end

    it 'keeps one increment when the same pair is inserted concurrently' do
      status = Fabricate(:status)
      actor = account
      writer = -> { described_class.create!(account: actor, status: Status.find(status.id)) }

      expect do
        with_waiting_writer(writer) do
          described_class.create!(account: actor, status: status)
          nil
        end
      end.to raise_error(ActiveRecord::RecordNotUnique)

      expect(status.reload.favourites_count).to eq(1)
      expect(described_class.count_for(status.id)).to eq(1)
    end

    it 'deletes only once when two workers already resolved the same favourite row' do
      favourite = Fabricate(:favourite)
      untouched = Fabricate(:favourite, status: favourite.status)
      contenders = Array.new(2) do
        -> { described_class.destroy(described_class.fetch_entry(favourite.id) || favourite, status: Status.find(favourite.status_id)) }
      end

      expect(concurrent(*contenders).compact.map(&:id)).to eq([favourite.id])
      expect(untouched.status.reload.favourites_count).to eq(1)
      expect(described_class.fetch_entry(untouched.id)).to be_present
    end

    it 'does not delete a different owner’s favourite using a stale entry', :aggregate_failures do
      favourite = Fabricate(:favourite)
      next_owner = Fabricate(:account)
      status = favourite.status
      notification = Fabricate(:notification, account: status.account, type: :favourite, activity: favourite)
      described_class.reattribute(favourite.account_id, next_owner.id)
      expect(Favourites::Queries::Delete).not_to receive(:call)

      expect(described_class.destroy(favourite, status:)).to be_nil
      expect(described_class.fetch_entry(favourite.id).account_id).to eq(next_owner.id)
      expect(Notifications.exists?(notification.id)).to be(true)
      expect(status.reload.favourites_count).to eq(1)
    end

    it 'destroys a notification committed while removal waits for the favourite lock' do
      favourite = Fabricate(:favourite)
      writer = -> { described_class.destroy(favourite, status: Status.find(favourite.status_id)) }
      notification, result = with_waiting_writer(writer) do |db|
        db.select_value("SELECT id FROM favourites WHERE id = #{favourite.id} FOR UPDATE")
        -> { Fabricate(:notification, account: favourite.status.account, type: :favourite, activity: favourite) }
      end

      expect(result).to eq(favourite)
      expect(Notifications.exists?(notification.id)).to be false
    end

    it 'moves nonconflicting rows without changing counters in the historical maintenance path' do
      require 'mastodon/cli/maintenance'
      source = Fabricate(:account)
      destination = Fabricate(:account)
      moved = Fabricate(:favourite, account: source)
      conflict = Fabricate(:favourite, account: source)
      Fabricate(:favourite, account: destination, status: conflict.status)
      moved_after_conflict = Fabricate(:favourite, account: source)

      ApplicationRecord.with_connection do |connection|
        connection.transaction do
          Mastodon::CLI::Maintenance::InteractionRows.move(connection, :favourites, :account_id, source.id, destination.id)
        end
      end

      expect(described_class.fetch_entry(moved.id).account_id).to eq(destination.id)
      expect(described_class.fetch_entry(moved_after_conflict.id).account_id).to eq(destination.id)
      expect(described_class.fetch_entry(conflict.id).account_id).to eq(source.id)
      expect(conflict.status.reload.favourites_count).to eq(2)
    end
  end
end
