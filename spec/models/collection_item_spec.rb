# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CollectionItem do
  describe 'Validations' do
    subject { Fabricate.build(:collection_item) }

    it 'persists and reloads each named state' do
      collection = Fabricate(:collection)
      %i(pending accepted rejected revoked).each do |state|
        item = Fabricate(:collection_item, collection:, state:)
        expect(item.reload.state).to eq(state.to_s)
      end
    end

    it 'rejects unknown states and a position that is not a positive integer', :aggregate_failures do
      subject.state = :unknown
      expect(subject).not_to be_valid
      expect(subject.errors[:state]).not_to be_empty

      subject.state = :pending
      [0, -1, '1garbage', '1.5', 'abc'].each do |value|
        subject.position = value
        expect(subject).not_to be_valid
        expect(subject.errors[:position]).not_to be_empty
      end
    end

    context 'when account inclusion is accepted' do
      subject { Fabricate.build(:collection_item, state: :accepted) }

      it { is_expected.to validate_presence_of(:account) }
    end

    context 'when item is not local' do
      subject { Fabricate.build(:collection_item, collection: remote_collection, account:) }

      let(:account) { Fabricate.build(:remote_account) }
      let(:remote_collection) { Fabricate.build(:collection, local: false) }

      it { is_expected.to validate_presence_of(:uri) }

      context 'when account is not present' do
        subject { Fabricate.build(:collection_item, collection: remote_collection, account: nil) }

        it { is_expected.to validate_presence_of(:approval_uri) }
      end

      context 'when account is local' do
        let(:account) { Fabricate.build(:account) }

        it { is_expected.to_not validate_presence_of(:uri) }
      end
    end

    context 'when account is not present' do
      subject { Fabricate.build(:unverified_remote_collection_item) }

      it { is_expected.to validate_presence_of(:object_uri) }

      context 'when another item without account exists' do
        subject { Fabricate.build(:unverified_remote_collection_item, collection:) }

        let(:collection) { Fabricate(:remote_collection) }

        before do
          Fabricate(:unverified_remote_collection_item, collection:)
          collection.reload
        end

        it { is_expected.to be_valid }
      end
    end
  end

  describe 'Creation' do
    let(:collection) { Fabricate(:collection) }
    let(:other_collection) { Fabricate(:collection) }
    let(:account) { Fabricate(:account) }
    let(:other_account) { Fabricate(:account) }

    it 'automatically sets the `position` if absent' do
      first_item = collection.collection_items.create(account:)
      second_item = collection.collection_items.create(account: other_account)
      unrelated_item = other_collection.collection_items.create(account:)
      custom_item = other_collection.collection_items.create(account: other_account, position: 7)

      expect(first_item.position).to eq 1
      expect(second_item.position).to eq 2
      expect(unrelated_item.position).to eq 1
      expect(custom_item.position).to eq 7
    end

    it 'automatically sets the position if explicitly set to `nil`' do
      item = collection.collection_items.create!(account:, position: nil)

      expect(item.position).to eq 1
    end

    it 'keeps an explicit first position when other members already exist' do
      collection.collection_items.create!(account:, position: 5)
      item = collection.collection_items.create!(account: other_account, position: 1)

      expect(item.reload.position).to eq(1)
      expect(collection.reload.item_count).to eq(2)
      expect(collection.collection_items.map(&:id).first).to eq(item.id)
    end

    it 'does not persist unsaved associations or increment counts for an invalid position', :aggregate_failures do
      item = Fabricate.build(:collection_item, position: '1garbage')

      expect { expect(item.save).to be(false) }.not_to change(Collection, :count)
      expect(item.account).to be_new_record
      expect(item.collection).to be_new_record
    end

    it 'automatically sets `activity_uri` when account is remote' do
      item = collection.collection_items.create(account: Fabricate(:remote_account))

      expect(item.activity_uri).to be_present
    end
  end

  describe 'serialized membership writes', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    let(:collection) { Fabricate(:collection) }

    it 'counts pending and accepted slots, but tracks every row in item_count' do
      fill_slots(Collection::MAX_ITEMS - 1)
      rejected = collection.collection_items.create!(state: :rejected, object_uri: 'https://example.com/rejected')
      revoked = collection.collection_items.create!(state: :revoked, object_uri: 'https://example.com/revoked')
      target = Fabricate(:account)

      with_standalone_writer do
        pending = collection.collection_items.create!(account: target, state: :pending)
        expect(collection.reload.item_count).to eq(Collection::MAX_ITEMS + 2)
        expect(pending.accepted!).to be(true)
        expect(rejected.update(state: :pending)).to be(false)
        expect(rejected.errors.of_kind?(:base, :too_many)).to be(true)

        dupe = CollectionItem.create(collection:, account: target, state: :revoked)
        expect(dupe.errors.of_kind?(:account_id, :taken)).to be(true)
        expect(dupe).to be_new_record

        pending.revoke!
        revoked.pending!
      end

      expect(rejected.reload).to be_rejected
      expect(revoked.reload).to be_pending
      expect(collection.reload.item_count).to eq(Collection::MAX_ITEMS + 2)
    end

    it 'does not apply the local cap to remote collections' do
      remote = Fabricate(:remote_collection)
      fill_slots(Collection::MAX_ITEMS, parent: remote)

      with_standalone_writer { remote.collection_items.create!(object_uri: 'https://example.com/extra') }

      expect(remote.reload.item_count).to eq(Collection::MAX_ITEMS + 1)
    end

    it 'allocates distinct automatic positions after a concurrent committed add' do
      existing = collection
      first_account, second_account = Fabricate.times(2, :account)

      race_writers(-> { add_member(existing, first_account) }, -> { add_member(existing, second_account) })

      expect(existing.collection_items.map { |item| [item.account_id, item.position] }).to eq([[first_account.id, 1], [second_account.id, 2]])
      expect(existing.reload.item_count).to eq(2)
    end

    it 'lets only one writer take the last pending-or-accepted slot' do
      fill_slots(Collection::MAX_ITEMS - 1)
      first_account, second_account = Fabricate.times(2, :account)

      rejected = race_writers(-> { add_member(collection, first_account) }, -> { add_member(collection, second_account, state: :pending) })

      expect(rejected).to be_new_record
      expect(rejected.errors.of_kind?(:base, :too_many)).to be(true)
      expect(collection.reload.item_count).to eq(Collection::MAX_ITEMS)
      expect(collection.collection_items.last.account_id).to eq(first_account.id)
    end

    it 'rolls back a collection edit when a built member loses the last slot' do
      existing = collection
      original_name = existing.name
      fill_slots(Collection::MAX_ITEMS - 1)
      first_account, second_account = Fabricate.times(2, :account)
      built_item = existing.collection_items.build(account: second_account, state: :pending)

      race_writers(
        -> { add_member(existing, first_account) },
        -> { expect { existing.update!(name: 'not committed') }.to raise_error(Mastodon::Persistence::RecordInvalid) }
      )

      expect(built_item).to be_new_record
      expect(existing.reload).to have_attributes(name: original_name, item_count: Collection::MAX_ITEMS)
      expect(existing.collection_items.last.account_id).to eq(first_account.id)
    end

    it 'does not block an add to a different collection for the same account' do
      first = collection
      second = Fabricate(:collection)
      target = Fabricate(:account)

      with_standalone_writer do |source|
        contender = nil
        begin
          source.transaction do |db|
            set_lock_timeout(db)
            add_member(first, target)
            contender = Thread.new do
              source.transaction do |other_db|
                set_lock_timeout(other_db)
                add_member(second, target)
              end
            end
            expect(Timeout.timeout(4) { contender.value }).to be_persisted
          end
        ensure
          contender&.kill&.join if contender&.alive?
        end
      end

      expect(first.reload.item_count).to eq(1)
      expect(second.reload.item_count).to eq(1)
    end

    it 'rechecks duplicates after a competing pending insert, without counting the duplicate' do
      existing = collection
      target = Fabricate(:account)

      rejected = race_writers(-> { add_member(existing, target, state: :pending) }, -> { add_member(existing, target) })

      expect(rejected).to be_new_record
      expect(rejected.errors.of_kind?(:account_id, :taken)).to be(true)
      expect(existing.reload.item_count).to eq(1)
      expect(existing.collection_items.last).to be_pending
    end

    it 'reuses the last slot and position when the first writer rolls back' do
      fill_slots(Collection::MAX_ITEMS - 1)
      first_account, second_account = Fabricate.times(2, :account)

      winner = race_writers(-> { add_member(collection, first_account) }, -> { add_member(collection, second_account) }, roll_back: true)

      expect(winner).to have_attributes(account_id: second_account.id, position: Collection::MAX_ITEMS)
      expect(collection.reload.item_count).to eq(Collection::MAX_ITEMS)
      expect(collection.collection_items.map(&:account_id)).not_to include(first_account.id)
    end

    it 'waits on a new member account before locking its collection, like account merge does' do
      source_account, destination = Fabricate.times(2, :remote_account)
      remote = Fabricate(:remote_collection, account: source_account)
      merge_keys = { from_id: source_account.id, into: destination.id }

      item = race_writers(
        ->(db) { AccountMerge::Queries::LockAccounts.call(db, **merge_keys) },
        -> { remote.collection_items.create!(account: source_account, state: :pending, uri: 'https://example.com/item/merged') },
        while_blocked: lambda {
          Collection.write { |db| AccountMerge::Queries::Collections.call(db, **merge_keys, now: Time.now.utc.floor(6)) }
        }
      )

      expect(item.reload).to have_attributes(account_id: source_account.id, collection_id: remote.id)
      expect(remote.reload).to have_attributes(account_id: destination.id, item_count: 1)
    end

    it 'does not let stale metadata updates restore a revoked slot' do
      item = Fabricate(:collection_item, collection:)
      stale = described_class.find(item.id)

      with_standalone_writer do
        item.revoke!
        fill_slots(Collection::MAX_ITEMS)
        stale.update!(position: 333)
      end

      expect(item.reload).to have_attributes(state: 'revoked', position: 333)
      expect(collection.reload.item_count).to eq(Collection::MAX_ITEMS + 1)
    end

    it 'locks both parents in the same order for opposite moves and updates both counters' do
      first, second = [collection, Fabricate(:collection)].sort_by(&:id)
      first_item = Fabricate(:collection_item, collection: first)
      second_item = Fabricate(:collection_item, collection: second)

      race_writers(
        ->(db) { FeaturedCollections::Queries::LockCollectionMembership.call(db, collection_id: first.id) },
        -> { second_item.update!(collection: first) },
        while_blocked: -> { first_item.update!(collection: second) }
      )

      expect(first_item.reload.collection_id).to eq(second.id)
      expect(second_item.reload.collection_id).to eq(first.id)
      expect(first.reload.item_count).to eq(1)
      expect(second.reload.item_count).to eq(1)
    end

    it 'takes the parent lock before pruning or removing items and preserves survivor order' do
      remote = Fabricate(:remote_collection)
      first, second, third = (1..4).map do |position|
        remote.collection_items.create!(position:, uri: "https://example.com/item/#{position}", object_uri: 'https://example.com/person')
      end

      race_writers(
        ->(db) { FeaturedCollections::Queries::LockCollectionMembership.call(db, collection_id: remote.id) },
        -> { remote.collection_items.prune_missing!([first.uri, third.uri]) },
        while_blocked: -> { second.destroy! }
      )

      expect(remote.collection_items.map { |item| [item.id, item.position] }).to eq([[first.id, 1], [third.id, 3]])
      expect(remote.reload.item_count).to eq(2)
    end

    it 'does not decrement twice when removing an item a concurrent prune already deleted' do
      remote = Fabricate(:remote_collection)
      removed = remote.collection_items.create!(uri: 'https://example.com/stale', object_uri: 'https://example.com/person')
      kept = remote.collection_items.create!(uri: 'https://example.com/kept', object_uri: 'https://example.com/person')

      race_writers(
        ->(db) { FeaturedCollections::Queries::LockCollectionMembership.call(db, collection_id: remote.id) },
        -> { removed.destroy! },
        while_blocked: -> { remote.collection_items.prune_missing!([kept.uri]) }
      )

      expect(remote.collection_items.map(&:id)).to eq([kept.id])
      expect(remote.reload.item_count).to eq(1)
    end

    it 'rechecks expiry after the parent lock without grabbing child locks first' do
      saved = Fabricate(:collection_item, collection:, state: :rejected, updated_at: 25.hours.ago)
      expired = Fabricate(:collection_item, collection:, state: :revoked, updated_at: 25.hours.ago)

      race_writers(
        ->(db) { FeaturedCollections::Queries::LockCollectionMembership.call(db, collection_id: collection.id) },
        -> { Scheduler::CollectionItemCleanupScheduler.new.perform },
        while_blocked: -> { saved.accepted! }
      )

      expect(saved.reload).to be_accepted
      expect { expired.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(collection.reload.item_count).to eq(1)
    end

    def fill_slots(amount, parent: collection)
      amount.times { |i| parent.collection_items.create!(object_uri: "https://example.com/person/#{i}") }
    end

    def add_member(parent, account, state: :accepted)
      CollectionItem.create(collection: parent, account:, state:)
    end

    def race_writers(first, second, roll_back: false, while_blocked: nil)
      second_pid = Queue.new
      with_standalone_writer do |source|
        contender = nil
        begin
          source.transaction do |db|
            set_lock_timeout(db)
            first.arity.zero? ? first.call : first.call(db)
            contender = Thread.new do
              source.transaction do |other_db|
                set_lock_timeout(other_db)
                second_pid << other_db.pg.backend_pid
                second.call
              end
            end
            Timeout.timeout(4) do
              pid = second_pid.pop
              sleep 0.01 until blocked_by?(db, pid)
            end
            while_blocked&.call
            raise Mastodon::Persistence::Rollback if roll_back
          end
          Timeout.timeout(6) { contender.value }
        ensure
          contender&.kill&.join if contender&.alive?
        end
      end
    end

    def set_lock_timeout(db)
      db.pg.exec("SET LOCAL lock_timeout = '5s'").clear
    end

    def blocked_by?(db, pid)
      db.pg.exec_params('SELECT pg_backend_pid() = ANY(pg_blocking_pids($1)) AS blocked', [pid]) do |result|
        result[0].fetch('blocked').in?([true, 't'])
      end
    end
  end
end
