# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Graph unfollow write stock dispatch', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:follows'

  let!(:user) { Fabricate(:user) }
  let!(:target) { Fabricate(:account) }
  let(:actor) { user.account }

  around do |example|
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') { example.run }
  end

  before do
    allow(UnmergeWorker).to receive(:perform_async)
    allow(UnmergeWorker).to receive(:push_bulk) do |ids, &arguments_for|
      ids.each { |id| UnmergeWorker.perform_async(*arguments_for.call(id)) }
    end
    allow(ActivityPub::DeliveryWorker).to receive(:perform_async)
  end

  after do
    Account.where(id: [actor.id, target.id]).delete_all
  end

  it 'keeps stock cleanup of the follow, associated list membership, notification and endorsement', :aggregate_failures do
    follow = actor.follow!(target)
    pin = AccountPin.create!(account: actor, target_account: target)
    notification = Notification.create!(account: target, activity: follow, type: :follow)
    list = Fabricate(:list, account: actor)
    membership = list.list_accounts.create!(account: target)

    expect(request_unfollow).to include(endpoint: :account_unfollow, path: :stock)
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(following: false, requested: false, endorsed: false)
    expect(Follow.exists?(follow.id)).to be(false)
    expect(AccountPin.exists?(pin.id)).to be(false)
    expect(Notification.exists?(notification.id)).to be(false)
    expect(Lists::Membership.exists?(id: membership.id)).to be(false)
    expect(actor.reload.following_count).to eq(0)
    expect(target.reload.followers_count).to eq(0)
    expect(UnmergeWorker).to have_received(:perform_async).with(target.id, actor.id, 'home').once
    expect(UnmergeWorker).to have_received(:perform_async).with(target.id, list.id, 'list').once
    expect(ActivityPub::DeliveryWorker).to_not have_received(:perform_async)
  end

  context 'with a locked local target' do
    let!(:target) { Fabricate(:account, locked: true) }

    it 'removes only the pending request with no feed or delivery effects', :aggregate_failures do
      pending_request = actor.request_follow!(target)
      notification = Notification.create!(account: target, activity: pending_request, type: :follow_request)

      expect(request_unfollow).to include(path: :stock)
      expect(response.parsed_body).to include(following: false, requested: false)
      expect(FollowRequest.exists?(pending_request.id)).to be(false)
      expect(Notification.exists?(notification.id)).to be(false)
      expect(UnmergeWorker).to_not have_received(:perform_async)
      expect(ActivityPub::DeliveryWorker).to_not have_received(:perform_async)
    end
  end

  context 'with a remote ActivityPub target' do
    let!(:target) { Fabricate(:remote_account, protocol: :activitypub) }

    it 'keeps the stock Undo when removing a pending request', :aggregate_failures do
      pending_request = actor.request_follow!(target)
      actor.block_domain!(target.domain)

      expect(request_unfollow).to include(path: :stock)
      expect(response.parsed_body).to include(requested: false, domain_blocking: true)
      expect(FollowRequest.exists?(pending_request.id)).to be(false)
      expect(ActivityPub::DeliveryWorker).to have_received(:perform_async).with(match_json_values(type: 'Undo'), actor.id, target.inbox_url).once
      expect(UnmergeWorker).to_not have_received(:perform_async)
    end
  end

  it 'retains the relationship lock and retryable response even with no edge to remove', :aggregate_failures do
    lock_key = "lock:relationship:#{[actor.id, target.id].sort.join(':')}"
    allow(RedisLock).to receive(:acquire).and_wrap_original do |acquire, options, &block|
      acquire.call(options.merge(retry: false), &block)
    end

    RedisLock.acquire(redis:, key: lock_key, autorelease: 60) do |lock|
      expect(lock).to be_acquired
      expect(request_unfollow).to include(path: :stock)
      expect(response).to have_http_status(503)
    end

    expect(request_unfollow).to include(path: :stock)
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(following: false, requested: false)
    expect(UnmergeWorker).to_not have_received(:perform_async)
  end

  def request_unfollow
    capture_notifications('native.write_spike') do
      post "/api/v1/accounts/#{target.id}/unfollow", headers: headers.merge('X-Qsql-Write' => '1')
    end.sole.payload
  end
end
