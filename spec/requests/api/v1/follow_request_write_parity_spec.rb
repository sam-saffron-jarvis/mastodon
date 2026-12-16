# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Follow request write parity', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:follows'

  let(:sender) { Fabricate(:remote_account, protocol: :activitypub) }
  let(:recipient) { Fabricate(:account, locked: true) }
  let(:rollover) { Time.utc(2026, 2, 1, 12, 0, 0) + Rational(999_999_900, 1_000_000_000) }

  before do
    allow(LocalNotificationWorker).to receive(:perform_async)
    allow(ActivityPub::DeliveryWorker).to receive(:perform_async)
  end

  it 'truncates both insert timestamps before the second rolls over' do
    request = travel_to(rollover, with_usec: true) { sender.request_follow!(recipient) }

    expect(timestamps(request.id)).to eq([rollover.floor(6), rollover.floor(6)])
  end

  it 'truncates the option update timestamp before the second rolls over' do
    request = sender.request_follow!(recipient)
    created_at, = timestamps(request.id)
    travel_to(rollover, with_usec: true) { sender.request_follow!(recipient, notify: true) }

    expect(timestamps(request.id)).to eq([created_at, rollover.floor(6)])
  end

  it 'truncates the timestamp in both merge directions' do
    duplicate = Fabricate(:remote_account)
    outgoing = duplicate.request_follow!(recipient)
    incoming = recipient.request_follow!(duplicate)

    travel_to(rollover, with_usec: true) { AccountMerge::Consolidate.reattribute!(from: duplicate, into: sender) }

    expect([outgoing, incoming].map { |request| timestamps(request.id).last }).to eq([rollover.floor(6), rollover.floor(6)])
  end

  it 'replays the same inbound activity without rewriting the request or notifying twice' do
    request_id = receive_initial_follow
    old_timestamps = timestamps(request_id)
    events = observe_cache_deletes
    labels = request_statements { receive_follow }

    expect(labels).to eq(['FollowRequestQueries::ByPair'])
    expect(events).to eq(request_cache_keys(sender, recipient))
    expect(timestamps(request_id)).to eq(old_timestamps)
    expect(LocalNotificationWorker).to have_received(:perform_async).once
    expect(ActivityPub::DeliveryWorker).to_not have_received(:perform_async)
  end

  it 'orders duplicate inbound commit effects with a later follow, not at save time' do
    receive_initial_follow
    other = Fabricate(:remote_account)
    events = observe_cache_deletes

    Account.transaction do
      Account.transaction(requires_new: true) { receive_follow }
      Follow.create!(account: other, target_account: recipient)
      expect(events).to be_empty
    end

    expect(events.first(5)).to eq(request_cache_keys(sender, recipient) + request_cache_keys(other, recipient).first(2))
  end

  it 'does not run any cache deletes on rollback, even after a released savepoint' do
    request_id = receive_initial_follow
    old_timestamps = timestamps(request_id)
    events = observe_cache_deletes

    Account.transaction do
      Account.transaction(requires_new: true) { receive_follow }
      expect(events).to be_empty
      # Check a real rollback as well as no callback during the open transaction.
      receive_follow("#{activity_id}/replacement")
      raise ActiveRecord::Rollback
    end

    expect(events).to be_empty
    expect(timestamps(request_id)).to eq(old_timestamps)
    expect(ActiveRecord::Base.connection_pool.with_connection { |db| db.select_value("SELECT uri FROM follow_requests WHERE id = #{request_id}") }).to eq(activity_id)
  end

  it 'leaves an unchanged request_follow! a true no-op' do
    request = sender.request_follow!(recipient, notify: true, languages: ['en'])
    old_timestamps = timestamps(request.id)
    events = observe_cache_deletes
    labels = request_statements { sender.request_follow!(recipient, notify: true, languages: ['en']) }

    expect(labels).to eq(['FollowRequestQueries::ByPair'])
    expect(events).to be_empty
    expect(timestamps(request.id)).to eq(old_timestamps)
  end

  it 'reports the follow limit before an invalid language in the real API error' do
    user.account.account_stat.update!(following_count: FollowLimitValidator::LIMIT)
    post "/api/v1/accounts/#{recipient.id}/follow", headers:, params: { languages: ['not-a-locale'] }

    expect(response).to have_http_status(422)
    limit_message = I18n.t('users.follow_limit_reached', limit: FollowLimitValidator::LIMIT)
    expect(response.parsed_body).to eq('error' => "Validation failed: #{limit_message}, Languages is invalid")
  end

  it 'transfers pending list membership and queues the merges only on a successful commit', :aggregate_failures do
    local = Fabricate(:account)
    request = local.request_follow!(recipient, reblogs: false, notify: true, languages: ['en'])
    list = Lists::List.create!(local, title: 'Pending')
    membership = Lists::Membership.create!(list:, account: recipient)
    expect(membership.follow_request_id).to eq(request.id)

    Account.transaction do
      AuthorizeFollowService.new.call(local, recipient, notify_recipient: true)
      follow = Follow.find_pair(local, recipient)
      expect(follow).to have_attributes(show_reblogs: false, notify: true, languages: ['en'])
      expect(Lists::Membership.find(membership.id)).to have_attributes(follow_id: follow.id, follow_request_id: nil)
      expect(FollowRequests.find(request.id)).to be_nil
      expect(MergeWorker.jobs).to be_empty
      expect(LocalNotificationWorker).not_to have_received(:perform_async)
    end

    follow = Follow.find_pair(local, recipient)
    expect(MergeWorker).to have_enqueued_sidekiq_job(recipient.id, local.id, 'home').once
    expect(MergeWorker).to have_enqueued_sidekiq_job(recipient.id, list.id, 'list').once
    expect(LocalNotificationWorker).to have_received(:perform_async).with(recipient.id, follow.id, 'Follow', 'follow').once
  end

  it 'does not deliver acceptance or rejection from rolled-back changes', :aggregate_failures do
    request = sender.request_follow!(recipient)

    [AuthorizeFollowService, RejectFollowService].each do |service|
      Account.transaction do
        service.new.call(sender, recipient)
        expect(FollowRequests.find(request.id)).to be_nil
        raise ActiveRecord::Rollback
      end

      expect(FollowRequests.find(request.id)).to be_present
      expect(sender).not_to be_following(recipient)
      expect(ActivityPub::DeliveryWorker).not_to have_received(:perform_async)
    end
  end

  it 'cannot approve a different federation activity using a stale request', :aggregate_failures do
    stale = sender.request_follow!(recipient, uri: activity_id)
    replacement = FollowRequests.update!(stale, uri: "#{activity_id}/replacement")

    expect { AuthorizeFollowService.new.approve(stale) }.to raise_error(Mastodon::Persistence::RecordNotFound)
    expect(FollowRequests.find(stale.id)).to have_attributes(uri: replacement.uri)
    expect(sender).not_to be_following(recipient)
    expect(ActivityPub::DeliveryWorker).not_to have_received(:perform_async)
  end

  it 'does not replay approval or enqueue delivery when COMMIT reply is lost', :aggregate_failures do
    request = sender.request_follow!(recipient)
    expect(FollowRequestQueries::LockForAuthorization).to receive(:call).once.and_call_original
    allow(ApplicationRecord.lease_connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
      commit.call
      raise ActiveRecord::ConnectionFailed, 'lost follow request COMMIT reply'
    end

    expect { AuthorizeFollowService.new.call(sender, recipient, notify_recipient: true) }
      .to raise_error(ActiveRecord::ConnectionFailed, 'lost follow request COMMIT reply')
    expect(FollowRequests.find(request.id)).to be_nil
    expect(sender).to be_following(recipient)
    expect(ActivityPub::DeliveryWorker).not_to have_received(:perform_async)
    expect(LocalNotificationWorker).not_to have_received(:perform_async)
  end

  it 'rolls back a local pending request, refunds quota, and never runs the creation effect', :aggregate_failures do
    local = Fabricate(:account)
    delivered = []

    Account.transaction do
      Account.transaction(requires_new: true) do
        local.request_follow!(recipient, rate_limit: true) { |request| delivered << request.id }
      end
      expect(local).to be_requested(recipient)
      expect(remaining_for(local)).to eq('399')
      expect(delivered).to be_empty
      raise ActiveRecord::Rollback
    end

    expect(local).not_to be_requested(recipient)
    expect(remaining_for(local)).to eq('400')
    expect(delivered).to be_empty
  end

  it 'commits the creation effect once, without another charge when the request already exists', :aggregate_failures do
    local = Fabricate(:account)
    delivered = []
    original = nil

    Account.transaction do
      original = local.request_follow!(recipient, rate_limit: true) { |request| delivered << request.id }
      duplicate = local.request_follow!(recipient, notify: true, rate_limit: true) { |request| delivered << request.id }
      expect(duplicate).to have_attributes(id: original.id, notify: true)
      expect(delivered).to be_empty
    end

    expect(delivered).to eq([original.id])
    expect(remaining_for(local)).to eq('399')
  end

  it 'recovers only the committed pair winner, without retrying, charging or dispatching again', :aggregate_failures do
    local = Fabricate(:account)
    target = recipient
    caller = Thread.current
    delivered = []
    winner_id = nil
    attempts = 0
    allow(FollowRequestQueries::Insert).to receive(:call).and_wrap_original do |insert, db, **binds|
      if Thread.current == caller
        attempts += 1
        winner_id ||= on_separate_database_connection(ApplicationRecord) do
          winner = FollowRequests.create!(account: Account.find(local.id), target_account: Account.find(target.id), rate_limit: true) do |request|
            delivered << request.id
          end
          winner.id
        end
      end
      insert.call(db, **binds)
    end

    request = local.request_follow!(target, notify: true, rate_limit: true) { |created| delivered << created.id }

    expect(request).to have_attributes(id: winner_id, notify: true)
    expect(FollowRequests.find(winner_id)).to have_attributes(notify: true)
    expect(attempts).to eq(1)
    expect(delivered).to eq([winner_id])
    expect(remaining_for(local)).to eq('399')
  end

  it 'does not retry, compensate or deliver after losing pending-request COMMIT acknowledgement', :aggregate_failures do
    local = Fabricate(:account)
    target = recipient
    delivered = []
    expect(FollowRequestQueries::Insert).to receive(:call).once.and_call_original
    allow(ApplicationRecord.lease_connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
      commit.call
      raise ActiveRecord::ConnectionFailed, 'lost pending follow COMMIT reply'
    end

    expect { local.request_follow!(target, rate_limit: true) { |request| delivered << request.id } }
      .to raise_error(ActiveRecord::ConnectionFailed, 'lost pending follow COMMIT reply')
    expect(local).to be_requested(target)
    expect(remaining_for(local)).to eq('399')
    expect(delivered).to be_empty
  end

  it 'notifies a locked local recipient only when the API follow request commits', :aggregate_failures do
    source = user.account
    target = recipient
    request_headers = headers
    url = "/api/v1/accounts/#{target.id}/follow"

    Account.transaction do
      post url, headers: request_headers, params: { notify: true }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(requested: true, following: false)
      expect(LocalNotificationWorker).not_to have_received(:perform_async)
    end

    pending = FollowRequests.find_pair(source.id, target.id)
    expect(pending).to have_attributes(notify: true)
    post url, headers: request_headers, params: { notify: false }
    expect(FollowRequests.find(pending.id)).to have_attributes(notify: false)
    expect(LocalNotificationWorker).to have_received(:perform_async).with(target.id, pending.id, FollowRequests::ACTIVITY_TYPE, 'follow_request').once
    expect(ActivityPub::DeliveryWorker).not_to have_received(:perform_async)
  end

  it 'publishes one ActivityPub Follow for a committed request and none from a rollback', :aggregate_failures do
    source = Fabricate(:account)
    remote = sender
    service = FollowService.new
    request = nil

    Account.transaction do
      service.call(source, remote, with_rate_limit: true)
      expect(source).to be_requested(remote)
      expect(ActivityPub::DeliveryWorker).not_to have_received(:perform_async)
      raise ActiveRecord::Rollback
    end
    expect(source).not_to be_requested(remote)
    expect(remaining_for(source)).to eq('400')

    Account.transaction do
      request = service.call(source, remote, with_rate_limit: true)
      service.call(source, recipient, with_rate_limit: true)
      expect(ActivityPub::DeliveryWorker).not_to have_received(:perform_async)
    end

    expect(ActivityPub::DeliveryWorker).to have_received(:perform_async).with(
      match_json_values(type: 'Follow', id: request.uri, actor: ActivityPub::TagManager.instance.uri_for(source), object: remote.uri),
      source.id, remote.inbox_url, { 'bypass_availability' => true }
    ).once
  end

  def remaining_for(account)
    RateLimiter.new(account, family: :follows).to_headers.fetch('X-RateLimit-Remaining')
  end

  def activity_id
    "#{sender.uri}/follow/pending"
  end

  def receive_initial_follow
    receive_follow
    ApplicationRecord.with_connection do |db|
      db.select_values("SELECT id FROM follow_requests WHERE account_id = #{sender.id} AND target_account_id = #{recipient.id}").sole
    end
  end

  def receive_follow(id = activity_id)
    json = { 'id' => id, 'type' => 'Follow', 'actor' => sender.uri, 'object' => ActivityPub::TagManager.instance.uri_for(recipient) }
    ActivityPub::Activity.factory(json, sender).perform
  end

  def timestamps(id)
    ApplicationRecord.with_connection do |db|
      db.select_rows("SELECT created_at, updated_at FROM follow_requests WHERE id = #{id}").sole
    end
  end

  def request_cache_keys(source, target)
    [['relationships', source.id, target.id], ['relationships', target.id, source.id], "follow_recommendations/#{source.id}"]
  end

  def observe_cache_deletes
    [].tap do |events|
      allow(Rails.cache).to receive(:delete).and_wrap_original do |delete, key, *args|
        events << key
        delete.call(key, *args)
      end
    end
  end

  def request_statements(&block)
    capture_notifications('sql.qsql', &block).filter_map do |event|
      label = event.payload[:label]
      label if label.start_with?('FollowRequestQueries::')
    end
  end
end
