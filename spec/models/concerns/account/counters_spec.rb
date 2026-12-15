# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Account::Counters do
  let!(:account) { Fabricate(:account) }

  describe '#increment_count!' do
    let(:increment_by) { 15 }

    it 'increments the count' do
      expect(account.followers_count).to eq 0
      account.increment_count!(:followers_count)
      expect(account.followers_count).to eq 1
    end

    it 'increments the count in multi-threaded an environment' do
      multi_threaded_execution(increment_by) do
        account.increment_count!(:statuses_count)
      end

      expect(account.statuses_count).to eq increment_by
    end

    it 'updates last_status_at when discovering a new post' do
      status_created_at = Time.now.utc

      expect { account.increment_count!(:statuses_count, status_created_at:) }
        .to(change { account.reload.last_status_at })
    end

    it 'does not update last_status_at when discovering an older post' do
      account_stat = Fabricate(
        :account_stat,
        account: account,
        last_status_at: 1.day.ago.utc,
        statuses_count: 10
      )

      status_created_at = 2.days.ago.utc

      expect { account.increment_count!(:statuses_count, status_created_at:) }
        .to change { account_stat.reload.statuses_count }
        .and(not_change { account_stat.reload.last_status_at })
    end
  end

  describe '#decrement_count!' do
    let(:decrement_by) { 10 }

    it 'decrements the count' do
      account.followers_count = 15
      account.save!
      expect(account.followers_count).to eq 15
      account.decrement_count!(:followers_count)
      expect(account.followers_count).to eq 14
    end

    it 'decrements the count in multi-threaded an environment' do
      account.statuses_count = 15
      account.save!

      multi_threaded_execution(decrement_by) do
        account.decrement_count!(:statuses_count)
      end

      expect(account.statuses_count).to eq 5
    end

    it 'preserves last_status_at when decrementing statuses_count' do
      account_stat = Fabricate(
        :account_stat,
        account: account,
        last_status_at: 3.days.ago,
        statuses_count: 10
      )

      expect { account.decrement_count!(:statuses_count) }
        .to change { account_stat.reload.statuses_count }.by(-1)
        .and not_change { account_stat.reload.last_status_at }
    end
  end

  it 'refreshes the same snapshot from RETURNING and does not select the row again', :aggregate_failures do
    snapshot = account.account_stat
    expect(AccountStatQueries::Find).not_to receive(:call)
    expect(AccountStatQueries::FindByAccountId).not_to receive(:call)
    account.increment_count!(:followers_count)
    account.increment_count!(:following_count)
    expect(account.account_stat).to equal(snapshot)
    expect(snapshot).to be_persisted
    expect(snapshot).not_to be_changed
    expect(snapshot).to have_attributes(followers_count: 1, following_count: 1)
  end

  it 'unwinds a rolled back follow without retaining a phantom counter row', :aggregate_failures do
    AccountStat.where(account_id: account.id).delete_all
    snapshot = account.build_account_stat
    target = Fabricate(:account)
    Account.transaction(requires_new: true) do
      account.follow!(target)
      expect(snapshot.following_count).to eq(1)
      expect(target.followers_count).to eq(1)
      account.increment_count!(:followers_count)
      raise Mastodon::Persistence::Rollback
    end

    expect(account.account_stat).to equal(snapshot)
    expect(snapshot).to be_new_record
    expect(snapshot).to have_attributes(id: nil, following_count: 0, followers_count: 0)
    expect(target.followers_count).to eq(0)
    expect(AccountStat.for_account(account.id)).to be_nil
    expect(Follow.find_pair(account, target)).to be_nil
  end

  it 'keeps the outer write when an inner counter savepoint rolls back', :aggregate_failures do
    snapshot = account.account_stat
    Account.transaction(requires_new: true) do
      account.increment_count!(:following_count)
      Account.transaction(requires_new: true) do
        account.increment_count!(:following_count)
        expect(snapshot.following_count).to eq(2)
        raise Mastodon::Persistence::Rollback
      end
      expect(snapshot.following_count).to eq(1)
    end
    expect(snapshot).to be_persisted
    expect(snapshot.reload.following_count).to eq(1)
  end

  it 'loads stored stats in batch without replacing loaded counters or creating missing rows' do
    stats = Fabricate(:account_stat, account: account, followers_count: 42)
    fresh = Account.find(account.id)
    absent = Fabricate(:account)
    staged = Fabricate(:account)
    staged_stat = staged.account_stat
    staged_stat.followers_count = 18

    expect(AccountStat.preload_for_accounts([fresh, absent, staged])).to eq([fresh, absent, staged])

    expect(fresh.association_cached?(:account_stat)).to be(true)
    expect(fresh.account_stat).to eq(stats)
    expect(fresh.followers_count).to eq(42)
    expect(absent.association_cached?(:account_stat)).to be(true)
    expect(absent.followers_count).to eq(0)
    expect(AccountStat.for_account(absent.id)).to be_nil
    expect(staged.account_stat).to equal(staged_stat)
    expect(staged.followers_count).to eq(18)
  end

  it 'moves stats without rewriting counters and leaves both rows intact on a collision' do
    old_stats = Fabricate(:account_stat, account: account, followers_count: 25)
    survivor = Fabricate(:account)
    conflicting = Fabricate(:account_stat, followers_count: 40)

    AccountStat.reassign_account!(account.id, survivor.id)
    conflict_owner_id = conflicting.account_id
    AccountStat.reassign_account!(conflict_owner_id, survivor.id)

    expect(old_stats.reload).to have_attributes(account_id: survivor.id, followers_count: 25)
    expect(conflicting.reload).to have_attributes(account_id: conflict_owner_id, followers_count: 40)
    expect(AccountStat.for_account(survivor.id)).to eq(old_stats)
  end
end
