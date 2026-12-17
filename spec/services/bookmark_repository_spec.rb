# frozen_string_literal: true

require 'rails_helper'

RSpec.describe BookmarkRepository do
  let(:account) { Fabricate(:account) }
  let(:status) { Fabricate(:status) }

  describe '.create_or_find!' do
    it 'inserts one row and returns its attributes' do
      bookmark = described_class.create_or_find!(account: account, status: status)

      expect(bookmark.id).to be_present
      expect(bookmark.account_id).to eq(account.id)
      expect(bookmark.status_id).to eq(status.id)
      expect(described_class.count_for_account(account.id)).to eq(1)
    end

    it 'rejects a missing account without creating a bookmark' do
      status_id = status.id
      expect do
        expect { described_class.create_or_find!(account: nil, status: status) }
          .to raise_error(ActiveRecord::RecordInvalid) { |error| expect(error.record.errors.added?(:account, :required)).to be true }
      end.not_to change { ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM bookmarks WHERE status_id = #{status_id}") }
    end

    it 'rejects a missing status without creating a bookmark' do
      expect { described_class.create_or_find!(account: account, status: nil) }
        .to raise_error(ActiveRecord::RecordInvalid) { |error| expect(error.record.errors.added?(:status, :required)).to be true }
      expect(described_class.count_for_account(account.id)).to eq(0)
    end

    it 'is idempotent for an already bookmarked status' do
      first = described_class.create_or_find!(account: account, status: status)

      expect { described_class.create_or_find!(account: account, status: status) }.to(
        not_change { described_class.find_entry(first.id).updated_at }
          .and(not_change { described_class.count_for_account(account.id) })
      )
    end

    it 'does not consume a sequence value for a duplicate' do
      described_class.create_or_find!(account: account, status: status)
      sequence = -> { ActiveRecord::Base.connection.select_value('SELECT last_value FROM bookmarks_id_seq').to_i }
      before = sequence.call

      described_class.create_or_find!(account: account, status: status)

      expect(sequence.call).to eq(before)
    end

    it 'stores the original status when the target is a boost' do
      original = Fabricate(:status)
      boost = Fabricate(:status, reblog: original)

      bookmark = described_class.create_or_find!(account: account, status: boost)

      expect(bookmark.status_id).to eq(original.id)
      expect(described_class.find(account_id: account.id, status_id: boost.id)).to be_nil
      expect(described_class.find(account_id: account.id, status_id: original.id)).to be_present
    end

    it 'raises the stock uniqueness error when a boost normalises to an existing bookmark' do
      original = Fabricate(:status)
      boost = Fabricate(:status, reblog: original)
      described_class.create_or_find!(account: account, status: original)

      expect { described_class.create_or_find!(account: account, status: boost) }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Status has already been taken')
    end

    it 'checks the requested pair only once when the target is not a boost' do
      expect(Bookmarks::Queries::Exists).not_to receive(:call)

      described_class.create_or_find!(account: account, status: status)
    end

    it 'updates the statuses index for a new row' do
      allow(Chewy).to receive(:enabled?).and_return(true)
      allow(Chewy.strategy.current).to receive(:name).and_return(:base)
      allow(StatusesIndex).to receive(:update_index)

      described_class.create_or_find!(account: account, status: status)

      expect(StatusesIndex).to have_received(:update_index).with(status).once
    end

    it 'does not update the statuses index for a stored row' do
      described_class.create_or_find!(account: account, status: status)
      allow(Chewy).to receive(:enabled?).and_return(true)
      allow(Chewy.strategy.current).to receive(:name).and_return(:base)
      allow(StatusesIndex).to receive(:update_index)

      described_class.create_or_find!(account: account, status: status)

      expect(StatusesIndex).to_not have_received(:update_index)
    end
  end

  describe '.exists?' do
    it 'reports the pair and ignores another account' do
      described_class.create_or_find!(account: account, status: status)

      expect(described_class.exists?(account_id: account.id, status_id: status.id)).to be true
      expect(described_class.exists?(account_id: Fabricate(:account).id, status_id: status.id)).to be false
    end
  end

  describe '.status_ids' do
    it 'returns only this account page matches' do
      first = Fabricate(:status)
      second = Fabricate(:status)
      described_class.create_or_find!(account: account, status: first)
      described_class.create_or_find!(account: account, status: second)
      described_class.create_or_find!(account: Fabricate(:account), status: Fabricate(:status))

      expect(described_class.status_ids(account.id, [first.id, second.id])).to contain_exactly(first.id, second.id)
      expect(described_class.status_ids(account.id, [])).to eq([])
    end
  end

  describe '.local_account_ids' do
    it 'keeps local bookmarkers only' do
      remote = Fabricate(:account, domain: 'remote.example')
      described_class.create_or_find!(account: account, status: status)
      described_class.create_or_find!(account: remote, status: status)

      expect(described_class.local_account_ids(status.id)).to eq([account.id])
    end
  end

  describe SavedPosts do
    it 'returns kept statuses in bookmark-id order with the stock cursors' do
      first = BookmarkRepository.create_or_find!(account: account, status: Fabricate(:status))
      second = BookmarkRepository.create_or_find!(account: account, status: Fabricate(:status))
      third = BookmarkRepository.create_or_find!(account: account, status: Fabricate(:status))
      removed = BookmarkRepository.create_or_find!(account: account, status: Fabricate(:status))
      removed.status.discard

      expect(described_class.bookmarks(account.id, 10, {}).map(&:id)).to eq([third.id, second.id, first.id])
      expect(described_class.bookmarks(account.id, 10, { max_id: second.id }).map(&:id)).to eq([first.id])
      expect(described_class.bookmarks(account.id, 10, { since_id: first.id }).map(&:id)).to eq([third.id, second.id])
      expect(described_class.bookmarks(account.id, 10, { min_id: first.id }).map(&:id)).to eq([third.id, second.id])
      expect(described_class.bookmarks(account.id, 2, {}).map(&:id)).to eq([third.id, second.id])
      expect(described_class.bookmarks(account.id, 10, {}).map { |bookmark| bookmark.status.id }).to eq([third.status_id, second.status_id, first.status_id])
    end

    it 'keeps absent and NULL-producing cursor values distinct from zero', :aggregate_failures do
      bookmark = BookmarkRepository.create_or_find!(account: account, status: status)

      expect(described_class.bookmarks(account.id, 1, { min_id: nil, max_id: '' }).map(&:id)).to eq([bookmark.id])
      expect(described_class.bookmarks(account.id, 1, { min_id: '0', since_id: bookmark.id }).map(&:id)).to eq([bookmark.id])
      expect(described_class.bookmarks(account.id, 1, { max_id: '0' })).to be_empty
      expect(described_class.bookmarks(account.id, 1, { max_id: 'not-an-id' })).to be_empty
      expect(described_class.bookmarks(account.id, 1, { min_id: 'not-an-id' })).to be_empty
      expect(described_class.bookmarks(account.id, 0, { min_id: '0' })).to be_empty
    end

    it 'preserves the typed cursor range error even if the other bound is NULL' do
      expect { described_class.bookmarks(account.id, 1, { max_id: 'not-an-id', min_id: (2**63).to_s }) }
        .to raise_error(ActiveModel::RangeError)
    end

    it 'carries every status attribute and the bookmark cursor in one read' do
      bookmark = BookmarkRepository.create_or_find!(account: account, status: status)
      expected_status = status.reload.attributes
      events = capture_notifications(/\Asql\.(active_record|qsql)\z/) do
        entry = described_class.bookmarks(account.id, 1, {}).first
        expect(entry.id).to eq(bookmark.id)
        expect(entry.status).to have_attributes(account_id: status.account_id, id: status.id)
        expect(Status.instantiate(entry.status.to_h.except(:entry_id)).attributes).to eq(expected_status)
      end
      expect(events.map { |event| event.payload[:label] }).to eq(['Bookmarks::Queries::PageDown'])
    end

    it 'does not cross into another account' do
      BookmarkRepository.create_or_find!(account: account, status: status)
      other = BookmarkRepository.create_or_find!(account: Fabricate(:account), status: Fabricate(:status))

      expect(described_class.bookmarks(account.id, 10, {}).map(&:id)).to_not include(other.id)
    end
  end

  describe '.destroy' do
    it 'removes the row' do
      bookmark = described_class.create_or_find!(account: account, status: status)

      described_class.destroy(bookmark, account: account)

      expect(described_class.find_entry(bookmark.id)).to be_nil
      expect(described_class.count_for_account(account.id)).to eq(0)
    end

    it 'rewinds the cleanup cursor for a self-authored bookmark' do
      own_status = Fabricate(:status, account: account)
      policy = Fabricate(:account_statuses_cleanup_policy, account: account)
      bookmark = described_class.create_or_find!(account: account, status: own_status)
      policy.record_last_inspected(own_status.id + 1)

      described_class.destroy(bookmark, account: account)

      expect(policy.last_inspected).to eq(own_status.id)
    end

    it 'does not rewind the cleanup cursor for another author' do
      policy = Fabricate(:account_statuses_cleanup_policy, account: account)
      bookmark = described_class.create_or_find!(account: account, status: status)
      policy.record_last_inspected(status.id + 1)

      described_class.destroy(bookmark, account: account)

      expect(policy.last_inspected).to eq(status.id + 1)
    end

    it 'updates the statuses index after the delete' do
      bookmark = described_class.create_or_find!(account: account, status: status)
      allow(Chewy).to receive(:enabled?).and_return(true)
      allow(Chewy.strategy.current).to receive(:name).and_return(:base)
      allow(StatusesIndex).to receive(:update_index)

      described_class.destroy(bookmark, account: account)

      expect(StatusesIndex).to have_received(:update_index).with(status).once
    end
  end

  describe '.destroy_for_status' do
    it 'uses a single scoped statement and preserves each index callback' do
      bookmarks = Array.new(4) { described_class.create_or_find!(account: Fabricate(:account), status:) }
      retained = described_class.create_or_find!(account:, status: Fabricate(:status))
      allow(Chewy).to receive(:enabled?).and_return(true)
      allow(Chewy.strategy.current).to receive(:name).and_return(:base)
      allow(StatusesIndex).to receive(:update_index)

      events = capture_notifications('sql.qsql') { described_class.destroy_for_status(status) }

      expect(events.filter_map { |event| event.payload[:label] }.grep(/\ABookmarks::Queries::/).size).to eq(1)
      expect(StatusesIndex).to have_received(:update_index).with(status).exactly(bookmarks.size).times
      expect(bookmarks.map { |bookmark| described_class.find_entry(bookmark.id) }).to all(be_nil)
      expect(described_class.find_entry(retained.id)).to be_present
    end

    it 'rolls back all bookmarks when an index callback fails' do
      bookmarks = Array.new(2) { described_class.create_or_find!(account: Fabricate(:account), status:) }
      allow(Chewy).to receive(:enabled?).and_return(true)
      allow(Chewy.strategy.current).to receive(:name).and_return(:base)
      allow(StatusesIndex).to receive(:update_index).and_raise('index failed')

      expect do
        ApplicationRecord.transaction(requires_new: true) { described_class.destroy_for_status(status) }
      end.to raise_error('index failed')
      expect(bookmarks.map { |bookmark| described_class.find_entry(bookmark.id) }).to all(be_present)
    end

    it 'removes every account bookmark and rewinds only the author cleanup cursor' do
      own_status = Fabricate(:status, account: account)
      other_account = Fabricate(:account)
      own_bookmark = described_class.create_or_find!(account: account, status: own_status)
      other_bookmark = described_class.create_or_find!(account: other_account, status: own_status)
      policy = Fabricate(:account_statuses_cleanup_policy, account: account)
      policy.record_last_inspected(own_status.id + 1)

      described_class.destroy_for_status(own_status)

      expect(described_class.find_entry(own_bookmark.id)).to be_nil
      expect(described_class.find_entry(other_bookmark.id)).to be_nil
      expect(policy.last_inspected).to eq(own_status.id)
    end
  end

  describe 'the dependent status cleanup policy guard' do
    it 'does not rewind a remote account cursor even if historical data has a policy' do
      remote = Fabricate(:remote_account)
      remote_status = Fabricate(:status, account: remote)
      policy = Fabricate(:account_statuses_cleanup_policy, account: account)
      # Restored legacy data can violate today's local-account validation.
      ApplicationRecord.with_connection do |connection|
        connection.raw_connection.exec_params('UPDATE account_statuses_cleanup_policies SET account_id = $1 WHERE id = $2', [remote.id, policy.id])
      end
      policy = AccountStatusesCleanupPolicy.find(policy.id)
      policy.record_last_inspected(remote_status.id + 1)
      bookmark = described_class.create_or_find!(account: remote, status: remote_status)

      described_class.destroy_for_status(remote_status)

      expect(described_class.find_entry(bookmark.id)).to be_nil
      expect(policy.last_inspected).to eq(remote_status.id + 1)
    end
  end

  describe '.destroy_for_account' do
    it 'removes all of the account bookmarks' do
      bookmarks = Array.new(3) { described_class.create_or_find!(account: account, status: Fabricate(:status)) }
      kept = described_class.create_or_find!(account: Fabricate(:account), status: Fabricate(:status))

      described_class.destroy_for_account(account)

      expect(described_class.count_for_account(account.id)).to eq(0)
      expect(bookmarks.map { |bookmark| described_class.find_entry(bookmark.id) }).to all(be_nil)
      expect(described_class.find_entry(kept.id)).to be_present
    end
  end

  describe '.purge_batch' do
    it 'deletes without running the destroy cleanup rewind' do
      own_status = Fabricate(:status, account: account)
      policy = Fabricate(:account_statuses_cleanup_policy, account: account)
      bookmark = described_class.create_or_find!(account: account, status: own_status)
      policy.record_last_inspected(own_status.id + 1)

      described_class.purge_batch(account.id, [bookmark.id])

      expect(described_class.find_entry(bookmark.id)).to be_nil
      expect(policy.last_inspected).to eq(own_status.id + 1)
    end
  end

  describe '.each_account_batch' do
    it 'walks descending bookmark ids with statuses attached' do
      bookmarks = Array.new(3) { described_class.create_or_find!(account: account, status: Fabricate(:status)) }
      seen = []
      described_class.each_account_batch(account.id, limit: 2, descending: true, with_statuses: true) do |rows|
        seen.concat(rows)
      end

      expect(seen.map(&:id)).to eq(bookmarks.reverse.map(&:id))
      expect(seen.map { |row| row.status.id }).to eq(bookmarks.reverse.map(&:status_id))
    end
  end

  describe '.each_local_batch' do
    it 'reads every bookmark row, including remote bookmarkers' do
      local = described_class.create_or_find!(account: account, status: status)
      remote = described_class.create_or_find!(account: Fabricate(:account, domain: 'remote.example'), status: Fabricate(:status))
      seen = []
      described_class.each_local_batch(limit: 1) { |rows| seen.concat(rows) }

      expect(seen.map(&:id)).to contain_exactly(local.id, remote.id)
    end
  end

  describe 'dependent teardown callbacks' do
    it 'is wired into Status#destroy' do
      own_status = Fabricate(:status, account: account)
      bookmark = described_class.create_or_find!(account: account, status: own_status)
      policy = Fabricate(:account_statuses_cleanup_policy, account: account)
      policy.record_last_inspected(own_status.id + 1)

      own_status.destroy

      expect(described_class.find_entry(bookmark.id)).to be_nil
      expect(policy.last_inspected).to eq(own_status.id)
    end

    it 'is wired into Account#destroy' do
      bookmark = described_class.create_or_find!(account: account, status: status)

      account.destroy!

      expect(described_class.find_entry(bookmark.id)).to be_nil
    end
  end

  describe 'dependent readers' do
    it 'answers Account#bookmarked? through the proper status' do
      described_class.create_or_find!(account: account, status: status)

      expect(account.bookmarked?(status)).to be true
      expect(account.bookmarked?(Fabricate(:status, reblog: status))).to be true
    end

    it 'marks only saved posts in the page relationship map' do
      described_class.create_or_find!(account: account, status: status)

      expect(StatusRelationshipsPresenter.new([status, Fabricate(:status)], account.id).bookmarks_map).to eq(status.id => true)
    end

    it 'adds local bookmarkers to the private search audience' do
      described_class.create_or_find!(account: account, status: status)

      expect(status.searchable_by).to include(account.id)
    end

    it 'excludes cached media on bookmarked statuses from pruning', :aggregate_failures do
      attachment = Fabricate(:media_attachment, status: status, remote_url: 'https://example.com/remote.jpg')
      _, candidates = MediaMaintenance.cached_prune_candidates(before: 1.minute.from_now, keep_interacted: true)
      expect(candidates.to_a.flatten).to include(attachment)

      described_class.create_or_find!(account: account, status: status)

      expect(candidates.to_a.flatten).not_to include(attachment)
    end
  end

  describe 'Chewy index scope' do
    it 'preloads local bookmarker ids into searchable_by' do
      described_class.create_or_find!(account: account, status: status)
      row = StatusSearchSource.private_documents(ids: [status.id]).sole

      expect(row[:local_bookmarker_ids]).to eq([account.id])
      expect(row.searchable_by).to include(account.id)
    end
  end
end
