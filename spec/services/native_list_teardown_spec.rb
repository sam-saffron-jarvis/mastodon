# frozen_string_literal: true

require 'rails_helper'

# This covers three collaborating classes and their shared table effects, so a
# single described_class would be misleading.
RSpec.describe 'Native list teardown', :clean_committed_records, use_transactional_tests: false do # rubocop:disable RSpec/DescribeClass
  include Redisable
  include_context 'with the standalone writer'

  # The merge unique-conflict path needs the same implicit per-statement
  # transaction boundaries it has in production; the fixture transaction would
  # abort the whole example after a rescued unique violation.
  before { Setting.registrations_mode = 'open' }

  describe 'direct account destroy' do
    it 'removes owned lists and memberships, cleans their feeds and leaves other lists' do
      account = Fabricate(:account)
      member = Fabricate(:account)
      other_owner = Fabricate(:account)
      account.follow!(member)
      other_owner.follow!(account)

      owned = Lists::List.create!(account, title: 'owned')
      owned.add_members!(member)
      other_list = Lists::List.create!(other_owner, title: 'other')
      other_list.add_members!(account)

      owned_feed = FeedManager.instance.key(:list, owned.id)
      redis.zadd(owned_feed, 1, '1')

      account.destroy!

      expect(Lists::List.exists?(id: owned.id)).to be(false)
      expect(Lists::Membership.for_list(owned.id)).to be_empty
      expect(Lists::Membership.for_list(other_list.id)).to be_empty
      expect(Lists::List.find!(other_list.id)).to be_present
      expect(redis.exists(owned_feed)).to eq(0)
    end
  end

  describe 'DeleteAccountService' do
    it 'purges owned lists, their memberships, memberships elsewhere and their feeds' do
      account = Fabricate(:account)
      member = Fabricate(:account)
      other_owner = Fabricate(:account)
      account.follow!(member)
      other_owner.follow!(account)

      owned = Lists::List.create!(account, title: 'owned')
      owned.add_members!(member)
      other_list = Lists::List.create!(other_owner, title: 'other')
      other_list.add_members!(account)

      owned_feed = FeedManager.instance.key(:list, owned.id)
      redis.zadd(owned_feed, 1, '1')

      allow(FeedManager.instance).to receive(:clean_feeds!).and_call_original

      with_standalone_writer do
        DeleteAccountService.new.call(account, reserve_username: true, reserve_email: true, skip_side_effects: true)
      end

      expect(FeedManager.instance).to have_received(:clean_feeds!).with(:home, [account.id]).once
      expect(FeedManager.instance).to have_received(:clean_feeds!).with(:list, [owned.id]).once
      expect(Lists::List.exists?(id: owned.id)).to be(false)
      expect(Lists::Membership.for_list(owned.id)).to be_empty
      expect(Lists::Membership.for_list(other_list.id)).to be_empty
      expect(Lists::List.find!(other_list.id)).to be_present
      expect(redis.exists(owned_feed)).to eq(0)
    end

    it 'does not clean list feeds for a remote account purge' do
      account = Fabricate(:remote_account)
      owned = Lists::List.create!(account, title: 'owned')
      owned.add_members!(account)
      feed = FeedManager.instance.key(:list, owned.id)
      redis.zadd(feed, 1, '1')

      DeleteAccountService.new.call(account, skip_side_effects: true)

      expect(Lists::List.exists?(id: owned.id)).to be(false)
      expect(Lists::Membership.for_list(owned.id)).to be_empty
      expect(redis.zrange(feed, 0, -1)).to eq(['1'])
    end
  end

  it 'clears retained list members on an overwrite without clearing another owner’s list or the retained feed', :aggregate_failures do
    owner = Fabricate(:user).account
    other = Fabricate(:user).account
    kept = Fabricate(:list, account: owner, title: 'kept')
    omitted = Fabricate(:list, account: owner, title: 'omitted')
    foreign = Fabricate(:list, account: other, title: 'kept')
    kept.add_members!(owner)
    omitted.add_members!(owner)
    foreign.add_members!(other)
    kept_feed = FeedManager.instance.key(:list, kept.id)
    omitted_feed = FeedManager.instance.key(:list, omitted.id)
    redis.zadd(kept_feed, 1, '1')
    redis.zadd(omitted_feed, 2, '2')
    import = Fabricate(:bulk_import, account: owner, type: 'lists', overwrite: true, state: :in_progress, total_items: 1, imported_items: 0, processed_items: 0)
    row = Fabricate(:bulk_import_row, bulk_import: import, data: { 'list_name' => kept.title, 'acct' => owner.acct })

    with_standalone_writer { BulkImportService.new.call(import) }

    expect(Lists::List.owned(owner.id)).to contain_exactly(kept)
    expect(Account.by_ids(kept.member_account_ids)).to be_empty
    expect(Account.by_ids(foreign.member_account_ids)).to contain_exactly(other)
    expect(redis.zrange(kept_feed, 0, -1)).to eq(['1'])
    expect(redis.exists(omitted_feed)).to eq(0)
    expect(Import::RowWorker).to have_enqueued_sidekiq_job(row.id).once
  end

  it 'moves the active list membership with a rewritten follow to the new local profile', :aggregate_failures do
    owner, source, target = Fabricate.times(3, :user).map(&:account)
    owner.follow!(source)
    list = Fabricate(:list, account: owner)
    list.add_members!(source)
    original = Lists::Membership.for_list(list.id).sole

    with_standalone_writer { MoveWorker.new.perform(source.id, target.id) }

    moved = Lists::Membership.for_list(list.id).sole
    expect(moved).to have_attributes(id: original.id, account_id: target.id, follow_id: original.follow_id)
    expect(moved.follow.target_account_id).to eq(target.id)
    expect(owner.following?(source)).to be(false)
    expect(owner.following?(target)).to be(true)
  end

  describe 'AccountMerge::Consolidate.reattribute!' do
    it 'moves memberships and skips the duplicate that the unique index rejects' do
      account = Fabricate(:account)
      other = Fabricate(:account)
      owner = Fabricate(:account)
      owner.follow!(account)
      owner.follow!(other)

      shared = Lists::List.create!(owner, title: 'shared')
      shared.add_members!(other)
      shared.add_members!(account)
      only_source = Lists::List.create!(owner, title: 'source only')
      only_source.add_members!(other)

      # other_account is the duplicate being merged into the receiver.
      AccountMerge::Consolidate.reattribute!(from: other, into: account)

      # The duplicate row is skipped, exactly like the stock per-row rescue.
      expect(Lists::Membership.for_list(shared.id).map(&:account_id)).to contain_exactly(account.id, other.id)
      expect(Lists::Membership.for_list(only_source.id).map(&:account_id)).to eq([account.id])

      other.destroy!

      expect(Lists::Membership.for_list(shared.id).map(&:account_id)).to eq([account.id])
    end
  end
end
