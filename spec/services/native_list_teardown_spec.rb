# frozen_string_literal: true

require 'rails_helper'

# This covers three collaborating classes and their shared table effects, so a
# single described_class would be misleading.
RSpec.describe 'Native list teardown', :clean_committed_records, use_transactional_tests: false do # rubocop:disable RSpec/DescribeClass
  include Redisable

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
      owned.accounts << member
      other_list = Lists::List.create!(other_owner, title: 'other')
      other_list.accounts << account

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
      owned.accounts << member
      other_list = Lists::List.create!(other_owner, title: 'other')
      other_list.accounts << account

      owned_feed = FeedManager.instance.key(:list, owned.id)
      redis.zadd(owned_feed, 1, '1')

      allow(FeedManager.instance).to receive(:clean_feeds!).and_call_original

      DeleteAccountService.new.call(account, reserve_username: true, reserve_email: true, skip_side_effects: true)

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
      owned.accounts << account
      feed = FeedManager.instance.key(:list, owned.id)
      redis.zadd(feed, 1, '1')

      DeleteAccountService.new.call(account, skip_side_effects: true)

      expect(Lists::List.exists?(id: owned.id)).to be(false)
      expect(Lists::Membership.for_list(owned.id)).to be_empty
      expect(redis.zrange(feed, 0, -1)).to eq(['1'])
    end
  end

  describe 'Account#merge_with!' do
    it 'moves memberships and skips the duplicate that the unique index rejects' do
      account = Fabricate(:account)
      other = Fabricate(:account)
      owner = Fabricate(:account)
      owner.follow!(account)
      owner.follow!(other)

      shared = Lists::List.create!(owner, title: 'shared')
      shared.accounts << other
      shared.accounts << account
      only_source = Lists::List.create!(owner, title: 'source only')
      only_source.accounts << other

      # other_account is the duplicate being merged into the receiver.
      account.merge_with!(other)

      # The duplicate row is skipped, exactly like the stock per-row rescue.
      expect(Lists::Membership.for_list(shared.id).map(&:account_id)).to contain_exactly(account.id, other.id)
      expect(Lists::Membership.for_list(only_source.id).map(&:account_id)).to eq([account.id])

      other.destroy!

      expect(Lists::Membership.for_list(shared.id).map(&:account_id)).to eq([account.id])
    end
  end
end
