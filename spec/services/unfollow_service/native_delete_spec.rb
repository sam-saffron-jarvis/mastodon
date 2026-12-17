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

  it 'deletes just the follow row in one transaction and retains callback and unmerge order', :aggregate_failures do
    pin = AccountPin.create!(account: follow.account, target_account: followee)
    notification = Fabricate(:notification, account: followee, activity: follow, type: :follow)
    membership = Lists::Membership.create!(list:, account: followee)

    expect(RedisLock).to receive(:acquire).with(hash_including(key: "lock:relationship:#{[follower.id, followee.id].sort.join(':')}")).ordered.and_call_original
    expect(Lists::List).to receive(:owned_ids_with_member).with(follower.id, followee.id).ordered.and_call_original
    expect(Relationships::Follows::Queries::Delete).to receive(:call).with(anything, id: follow.id).once.ordered.and_wrap_original do |delete, db, **binds|
      expect(Follow.current_transaction).to be_open
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      expect(Notifications.exists?(notification.id)).to be(false)
      expect(AccountPin.exists?(pin.id)).to be(true)
      delete.call(db, **binds)
    end
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Rails.cache).to receive(:delete).with(relationship_cache_key).once.ordered.and_call_original
    expect(Rails.cache).to receive(:delete).with(reverse_cache_key).once.ordered.and_call_original
    expect(Rails.cache).to receive(:delete).with(recommendations_key).once.ordered.and_call_original
    expect(UnmergeWorker).to receive(:perform_async).with(followee.id, follower.id, 'home').once.ordered.and_call_original
    expect(UnmergeWorker).to receive(:push_bulk).with([list.id]).once.ordered.and_call_original

    expect(unfollow).to have_attributes(id: follow.id, destroyed?: true)
    expect(Follow.lookup(follow.id)).to be_nil
    expect(AccountPin.exists?(pin.id)).to be(false)
    expect(Lists::Membership.exists?(id: membership.id)).to be(false)
    expect(follower.reload.following_count).to eq(0)
    expect(followee.reload.followers_count).to eq(0)
    expect(UnmergeWorker.jobs.pluck('args')).to eq([[followee.id, follower.id, 'home'], [followee.id, list.id, 'list']])
    expect(ActivityPub::DeliveryWorker.jobs).to be_empty
  end

  it 'does not retry or check the pending request if the typed delete raises after SQL', :aggregate_failures do
    notification = Fabricate(:notification, account: followee, activity: follow, type: :follow)
    membership = Lists::Membership.create!(list:, account: followee)
    expect(FollowRequests).to_not receive(:find_pair)
    expect(Relationships::Follows::Queries::Delete).to receive(:call).once.and_wrap_original do |delete, db, **binds|
      delete.call(db, **binds)
      raise 'delete acknowledgement failure'
    end

    expect { unfollow }.to raise_error(RuntimeError, 'delete acknowledgement failure')
    expect(Follow.lookup(follow.id)).to be_present
    expect(Notifications.exists?(notification.id)).to be(true)
    expect(Lists::Membership.exists?(id: membership.id)).to be(true)
    expect(UnmergeWorker.jobs).to be_empty
  end

  it 'handles a concurrent delete without checking a pending request', :aggregate_failures do
    follow_id = follow.id
    allow(Lists::List).to receive(:owned_ids_with_member).and_wrap_original do |lookup, *args|
      ApplicationRecord.connection.exec_delete('DELETE FROM follows WHERE id = $1', 'Remove stale follow fixture', [follow_id])
      lookup.call(*args)
    end
    expect(FollowRequests).to_not receive(:find_pair)
    expect(Relationships::Follows::Queries::Delete).to receive(:call).once.and_wrap_original do |delete, db, **binds|
      delete.call(db, **binds).tap { |rows| expect(rows).to eq(0) }
    end
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Rails.cache).to_not receive(:delete).with(relationship_cache_key)

    expect(unfollow).to have_attributes(id: follow_id, destroyed?: true)
    expect(UnmergeWorker.jobs).to be_empty
    expect(ActivityPub::DeliveryWorker.jobs).to be_empty
  end

  it 'checks the pending request when there is no follow', :aggregate_failures do
    request = fabricate_follow_request(account: follower, target_account: followee)
    expect(Relationships::Follows::Queries::Delete).to_not receive(:call)
    expect(Lists::List).to_not receive(:owned_ids_with_member)

    expect(unfollow).to have_attributes(id: request.id)
    expect(FollowRequests.find(request.id)).to be_nil
    expect(UnmergeWorker.jobs).to be_empty
  end

  it 'skips unmerging without looking up list IDs', :aggregate_failures do
    follow_id = follow.id
    expect(Lists::List).to_not receive(:owned_ids_with_member)

    expect(unfollow(skip_unmerge: true)).to have_attributes(id: follow_id, destroyed?: true)
    expect(UnmergeWorker.jobs).to be_empty
  end

  it 'restores the relationship and dependent data on outer rollback without publishing', :aggregate_failures do
    follow_id = follow.id
    notification = Fabricate(:notification, account: followee, activity: follow, type: :follow)
    membership = Lists::Membership.create!(list:, account: followee)

    Follow.transaction do
      expect(unfollow).to have_attributes(id: follow_id, destroyed?: true)
      expect(Follow.lookup(follow_id)).to be_nil
      expect(UnmergeWorker.jobs).to be_empty
      raise Mastodon::Persistence::Rollback
    end

    expect(Follow.lookup(follow_id)).to be_present
    expect(Notifications.exists?(notification.id)).to be(true)
    expect(Lists::Membership.exists?(id: membership.id)).to be(true)
    expect(follower.reload.following_count).to eq(1)
    expect(followee.reload.followers_count).to eq(1)
    expect(UnmergeWorker.jobs).to be_empty
    expect(ActivityPub::DeliveryWorker.jobs).to be_empty
  end

  context 'when the target is remote' do
    let(:followee) { Fabricate(:remote_account, protocol: :activitypub) }

    it 'does not send Undo or unmerge after losing the delete COMMIT reply', :aggregate_failures do
      follow_id = follow.id
      expect(Relationships::Follows::Queries::Delete).to receive(:call).once.and_wrap_original do |delete, db, **binds|
        delete.call(db, **binds).tap do
          connection = ApplicationRecord.connection_pool.active_connection
          allow(connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
            commit.call
            raise Mastodon::Persistence::ConnectionFailed, 'lost unfollow COMMIT acknowledgement'
          end
        end
      end

      expect { unfollow }.to raise_error(Mastodon::Persistence::ConnectionFailed, 'lost unfollow COMMIT acknowledgement')

      expect(Follow.lookup(follow_id)).to be_nil
      expect(follower.reload.following_count).to eq(0)
      expect(followee.reload.followers_count).to eq(0)
      expect(unfollow).to be_nil
      expect(UnmergeWorker.jobs).to be_empty
      expect(ActivityPub::DeliveryWorker.jobs).to be_empty
    end

    it 'sends an Undo after deleting a remote follow' do
      follow_id = follow.id

      expect { expect(unfollow).to have_attributes(id: follow_id, destroyed?: true) }
        .to enqueue_sidekiq_job(ActivityPub::DeliveryWorker).with(match_json_values(type: 'Undo'), follower.id, followee.inbox_url)
    end
  end

  def unfollow(**options)
    service.call(follower, followee, **options)
  end
end
