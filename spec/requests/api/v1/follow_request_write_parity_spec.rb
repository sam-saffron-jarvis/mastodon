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

    travel_to(rollover, with_usec: true) { sender.merge_with!(duplicate) }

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
    expect(Follow.connection_pool.with_connection { |db| db.select_value("SELECT uri FROM follow_requests WHERE id = #{request_id}") }).to eq(activity_id)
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
      follow = Follow.find_by!(account: local, target_account: recipient)
      expect(follow).to have_attributes(show_reblogs: false, notify: true, languages: ['en'])
      expect(Lists::Membership.find(membership.id)).to have_attributes(follow_id: follow.id, follow_request_id: nil)
      expect(FollowRequests.find(request.id)).to be_nil
      expect(MergeWorker.jobs).to be_empty
      expect(LocalNotificationWorker).not_to have_received(:perform_async)
    end

    follow = Follow.find_by!(account: local, target_account: recipient)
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
