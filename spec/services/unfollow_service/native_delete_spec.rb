# frozen_string_literal: true

require 'rails_helper'

RSpec.describe UnfollowService, :clean_committed_records, use_transactional_tests: false do
  subject(:service) { described_class.new }

  let(:follower) { Fabricate(:account) }
  let(:followee) { Fabricate(:account) }
  let(:follow) { follower.follow!(followee) }
  let(:list) { Fabricate(:list, account: follower) }
  let(:relationship_cache_key) { ['relationships', follower.id, followee.id] }
  let(:reverse_cache_key) { ['relationships', followee.id, follower.id] }
  let(:recommendations_key) { "follow_recommendations/#{follower.id}" }

  it 'deletes just the follow row in the stock transaction and retains callback and unmerge order', :aggregate_failures do
    pin = AccountPin.create!(account: follow.account, target_account: followee)
    notification = Notification.create!(account: followee, activity: follow, type: :follow)
    membership = list.list_accounts.create!(account: followee)

    expect(RedisLock).to receive(:acquire).with(hash_including(key: "lock:relationship:#{[follower.id, followee.id].sort.join(':')}")).ordered.and_call_original
    expect(Lists::List).to receive(:owned_ids_with_member).with(follower.id, followee.id).ordered.and_call_original
    expect(NativeUnfollowQueries::DeleteFollow.variant).to receive(:call).with(anything, id: follow.id).once.ordered.and_wrap_original do |delete, db, **binds|
      expect(Follow.current_transaction).to be_open
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      expect(Notification.exists?(notification.id)).to be(false)
      expect(AccountPin.exists?(pin.id)).to be(true)
      delete.call(db, **binds)
    end
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Rails.cache).to receive(:delete).with(relationship_cache_key).once.ordered.and_call_original
    expect(Rails.cache).to receive(:delete).with(reverse_cache_key).once.ordered.and_call_original
    expect(Rails.cache).to receive(:delete).with(recommendations_key).once.ordered.and_call_original
    expect(UnmergeWorker).to receive(:perform_async).with(followee.id, follower.id, 'home').once.ordered.and_call_original
    expect(UnmergeWorker).to receive(:push_bulk).with([list.id]).once.ordered.and_call_original

    expect(native_unfollow).to have_attributes(id: follow.id, destroyed?: true)
    expect(Follow.exists?(follow.id)).to be(false)
    expect(AccountPin.exists?(pin.id)).to be(false)
    expect(Lists::Membership.exists?(id: membership.id)).to be(false)
    expect(follower.reload.following_count).to eq(0)
    expect(followee.reload.followers_count).to eq(0)
    expect(UnmergeWorker.jobs.pluck('args')).to eq([[followee.id, follower.id, 'home'], [followee.id, list.id, 'list']])
    expect(ActivityPub::DeliveryWorker.jobs).to be_empty
  end

  it 'does not retry or check the pending request if the typed delete raises after SQL', :aggregate_failures do
    notification = Notification.create!(account: followee, activity: follow, type: :follow)
    membership = list.list_accounts.create!(account: followee)
    expect(FollowRequests).to_not receive(:find_pair)
    expect(NativeUnfollowQueries::DeleteFollow.variant).to receive(:call).once.and_wrap_original do |delete, db, **binds|
      delete.call(db, **binds)
      raise 'delete acknowledgement failure'
    end

    expect { native_unfollow }.to raise_error(RuntimeError, 'delete acknowledgement failure')
    expect(Follow.exists?(follow.id)).to be(true)
    expect(Notification.exists?(notification.id)).to be(true)
    expect(Lists::Membership.exists?(id: membership.id)).to be(true)
    expect(UnmergeWorker.jobs).to be_empty
  end

  it 'leaves zero affected rows to Rails without checking a pending request', :aggregate_failures do
    follow_id = follow.id
    allow(Lists::List).to receive(:owned_ids_with_member).and_wrap_original do |lookup, *args|
      Follow.where(id: follow_id).delete_all
      lookup.call(*args)
    end
    expect(FollowRequests).to_not receive(:find_pair)
    expect(NativeUnfollowQueries::DeleteFollow.variant).to receive(:call).once.and_wrap_original do |delete, db, **binds|
      delete.call(db, **binds).tap { |rows| expect(rows).to eq(0) }
    end
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Rails.cache).to_not receive(:delete).with(relationship_cache_key)

    expect(native_unfollow).to have_attributes(id: follow_id, destroyed?: true)
    expect(UnmergeWorker.jobs.pluck('args')).to eq([[followee.id, follower.id, 'home']])
  end

  it 'uses the stock pending-request checkpoint when there is no follow', :aggregate_failures do
    request = fabricate_follow_request(account: follower, target_account: followee)
    expect(NativeUnfollowQueries::DeleteFollow.variant).to_not receive(:call)
    expect(Lists::List).to_not receive(:owned_ids_with_member)

    expect(native_unfollow).to have_attributes(id: request.id)
    expect(FollowRequests.find(request.id)).to be_nil
    expect(UnmergeWorker.jobs).to be_empty
  end

  it 'keeps a normal service call on the stock delete' do
    expect(NativeUnfollowQueries::DeleteFollow.variant).to_not receive(:call)

    expect { service.call(follow.account, followee) }
      .to change { Follow.exists?(follow.id) }.from(true).to(false)
  end

  it 'keeps skip_unmerge on the stock delete without looking up list IDs', :aggregate_failures do
    follow_id = follow.id
    expect(NativeUnfollowQueries::DeleteFollow.variant).to_not receive(:call)
    expect(Lists::List).to_not receive(:owned_ids_with_member)

    expect(native_unfollow(skip_unmerge: true)).to have_attributes(id: follow_id, destroyed?: true)
    expect(UnmergeWorker.jobs).to be_empty
  end

  it 'leaves an enclosing Rails transaction on the stock delete' do
    follow_id = follow.id
    expect(NativeUnfollowQueries::DeleteFollow.variant).to_not receive(:call)

    Follow.transaction do
      expect(native_unfollow).to have_attributes(id: follow_id, destroyed?: true)
      raise ActiveRecord::Rollback
    end

    expect(Follow.exists?(follow_id)).to be(true)
  end

  context 'when the target is remote' do
    let(:followee) { Fabricate(:remote_account, protocol: :activitypub) }

    it 'uses the stock delete and sends the Undo' do
      follow_id = follow.id
      expect(NativeUnfollowQueries::DeleteFollow.variant).to_not receive(:call)

      expect { expect(native_unfollow).to have_attributes(id: follow_id, destroyed?: true) }
        .to enqueue_sidekiq_job(ActivityPub::DeliveryWorker).with(match_json_values(type: 'Undo'), follower.id, followee.inbox_url)
    end
  end

  def native_unfollow(**options)
    service.call(follower, followee, native_delete: true, **options)
  end
end
