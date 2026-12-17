# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Account follow behavior', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:follows'

  let(:target) { Fabricate(:account) }
  let(:actor) { user.account }

  it 'commits the follow and counts before invalidation, notification, and feed merges', :aggregate_failures do
    list = Lists::List.create!(actor, title: 'Followed accounts')
    Lists::List.create!(actor, title: 'Empty list')
    keys = [['relationships', actor.id, target.id], ['relationships', target.id, actor.id], "follow_recommendations/#{actor.id}"]
    allow(Rails.cache).to receive(:delete).and_call_original
    keys.each { |key| expect(Rails.cache).to receive(:delete).with(key).once.ordered.and_call_original }
    expect(LocalNotificationWorker).to receive(:perform_async).with(target.id, kind_of(Integer), 'Follow', 'follow').once.ordered.and_wrap_original do |enqueue, *args|
      expect(Follow.current_transaction).not_to be_open
      expect(Follow.find(args[1])).to have_attributes(account_id: actor.id, target_account_id: target.id)
      expect(actor.reload.following_count).to eq(1)
      expect(target.reload.followers_count).to eq(1)
      expect(remaining).to eq('399')
      # A new membership is visible only once the relationship has committed.
      Lists::Membership.create!(list:, account: target)
      enqueue.call(*args)
    end
    expect(MergeWorker).to receive(:perform_async).with(target.id, actor.id, 'home').once.ordered.and_call_original
    expect(MergeWorker).to receive(:push_bulk).with([list.id]).once.ordered.and_call_original

    freeze_time do
      request_follow(reblogs: false, notify: true, languages: %w(en es), ref: 'profile')
      now = Time.current
      expect(redis.get("activity:interactions:#{now.beginning_of_day.to_i}").to_i).to eq(1)
      expect(redis.hget("activity:feature_usage:follow:#{now.beginning_of_day.to_i}", 'profile').to_i).to eq(1)
      expect(follow).to have_attributes(created_at: now, updated_at: now, show_reblogs: false, notify: true, languages: %w(en es))
    end

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(following: true, requested: false, showing_reblogs: false, notifying: true, languages: %w(en es))
    expect(URI.parse(follow.uri)).to have_attributes(host: Rails.configuration.x.local_domain, path: %r{\A/[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}\z})
    expect(HomeFeed.new(actor)).to be_regenerating
    expect(LocalNotificationWorker.jobs.pluck('args')).to eq([[target.id, follow.id, 'Follow', 'follow']])
    expect(MergeWorker.jobs.pluck('args')).to eq([[target.id, actor.id, 'home'], [target.id, list.id, 'list']])
    expect(ActivityPub::DeliveryWorker.jobs).to be_empty
  end

  it 'adds default options without marking an already populated feed partial', :aggregate_failures do
    actor.follow!(Fabricate(:account))

    request_follow

    expect(response).to have_http_status(:ok)
    expect(follow).to have_attributes(show_reblogs: true, notify: false, languages: nil)
    expect(actor.reload.following_count).to eq(2)
    expect(remaining).to eq('399')
    expect(HomeFeed.new(actor)).not_to be_regenerating
  end

  it 'checks both the follow cap and language validation before inserting or charging', :aggregate_failures do
    actor.account_stat.update!(following_count: FollowLimitValidator::LIMIT)
    expect(Relationships::Follows::Queries::Insert).not_to receive(:call)

    request_follow(languages: ['xx-invalid'])

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body[:error]).to include(I18n.t('users.follow_limit_reached', limit: FollowLimitValidator::LIMIT), 'Languages is invalid')
    expect(actor.reload.following_count).to eq(FollowLimitValidator::LIMIT)
    expect(remaining).to eq('400')
    expect(HomeFeed.new(actor)).to be_regenerating
    expect_no_confirmed_follow
  end

  it 'edits only supplied options and does not repeat first-follow effects or cache deletes', :aggregate_failures do
    original = actor.follow!(target, reblogs: false, languages: ['fr'])
    keys = [['relationships', actor.id, target.id], ['relationships', target.id, actor.id], "follow_recommendations/#{actor.id}"]
    allow(Rails.cache).to receive(:delete).and_call_original
    keys.each { |key| expect(Rails.cache).to receive(:delete).with(key).once.ordered.and_call_original }

    request_follow(notify: true, languages: [])

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(following: true, notifying: true, languages: [], showing_reblogs: false)
    expect(follow).to have_attributes(id: original.id, uri: original.uri, created_at: original.created_at, notify: true, languages: [], show_reblogs: false)
    edited_at = follow.updated_at

    request_follow(notify: true, languages: [])

    expect(response).to have_http_status(:ok)
    expect(follow.updated_at).to eq(edited_at)
    expect(actor.reload.following_count).to eq(1)
    expect(target.reload.followers_count).to eq(1)
    expect(remaining).to eq('400')
    expect(HomeFeed.new(actor)).not_to be_regenerating
    expect_no_follow_jobs
  end

  it 'rejects invalid option edits without changing the existing edge', :aggregate_failures do
    original = actor.follow!(target)
    expect(Relationships::Follows::Queries::UpdateAll).not_to receive(:call)

    request_follow(notify: true, languages: ['xx-invalid'])

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body[:error]).to include('Languages is invalid')
    expect(original.reload).to have_attributes(notify: false, languages: nil)
    expect(remaining).to eq('400')
    expect_no_follow_jobs
  end

  it 'does not retry the committed create if scheduling the notification raises', :aggregate_failures do
    expect(Relationships::Follows::Queries::Insert).to receive(:call).once.and_call_original
    expect(LocalNotificationWorker).to receive(:perform_async).once.and_raise('notification scheduling failed')

    expect { request_follow }.to raise_error('notification scheduling failed')

    expect(follow).to be_present
    expect(actor.reload.following_count).to eq(1)
    expect(target.reload.followers_count).to eq(1)
    expect(remaining).to eq('399')
    expect(MergeWorker.jobs).to be_empty
  end

  it 'checks block policy before editing an existing edge', :aggregate_failures do
    original = actor.follow!(target)
    target.block!(actor)

    request_follow(notify: true)

    expect(response).to have_http_status(:forbidden)
    expect(original.reload.notify).to be(false)
    expect_no_follow_jobs
  end

  it 'rejects an outgoing block without inserting or charging', :aggregate_failures do
    actor.block!(target)

    request_follow

    expect(response).to have_http_status(:forbidden)
    expect(remaining).to eq('400')
    expect_no_confirmed_follow
  end

  it 'checks self-follow before dispatch', :aggregate_failures do
    expect(FollowService).not_to receive(:new)

    post "/api/v1/accounts/#{actor.id}/follow", headers: headers

    expect(response).to have_http_status(:forbidden)
    expect(Follow.each_outgoing(actor.id).to_a).to be_empty
  end

  context 'with a locked local target' do
    let(:target) { Fabricate(:account, locked: true) }

    it 'creates and edits a pending request without merging feeds or counting the follow', :aggregate_failures do
      request_follow

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(following: false, requested: true)
      pending = FollowRequests.find_pair!(actor, target)

      request_follow(reblogs: false)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(following: false, requested: true, showing_reblogs: false)
      expect(FollowRequests.find_pair!(actor, target)).to have_attributes(id: pending.id, show_reblogs: false)
      expect(follow).to be_nil
      expect(actor.reload.following_count).to eq(0)
      expect(LocalNotificationWorker.jobs.pluck('args')).to eq([[target.id, pending.id, 'FollowRequest', 'follow_request']])
      expect(MergeWorker.jobs).to be_empty
    end

    it 'edits an existing confirmed edge without creating a request', :aggregate_failures do
      original = actor.follow!(target)

      request_follow(notify: true)

      expect(response).to have_http_status(:ok)
      expect(original.reload.notify).to be(true)
      expect(FollowRequests.find_pair(actor.id, target.id)).to be_nil
      expect_no_follow_jobs
    end
  end

  it 'edits a pending request even after the target unlocks', :aggregate_failures do
    pending = actor.request_follow!(target)

    request_follow(notify: true)

    expect(response).to have_http_status(:ok)
    expect(FollowRequests.find_pair!(actor, target)).to have_attributes(id: pending.id, notify: true)
    expect(remaining).to eq('400')
    expect(HomeFeed.new(actor)).not_to be_regenerating
    expect_no_confirmed_follow
  end

  it 'requests a follow for a silenced actor even when the target is open', :aggregate_failures do
    actor.silence!

    request_follow

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(following: false, requested: true)
    expect(follow).to be_nil
    expect(actor).to be_requested(target)
    expect(MergeWorker.jobs).to be_empty
  end

  context 'with a remote ActivityPub target' do
    let(:target) { Fabricate(:remote_account, protocol: :activitypub) }

    it 'only creates the pending request and its ActivityPub delivery', :aggregate_failures do
      request_follow

      expect(response).to have_http_status(:ok)
      # Preserve the API response for an open remote target even while pending.
      expect(response.parsed_body).to include(following: true, requested: false)
      expect(FollowRequests.find_pair!(actor, target).target_account_id).to eq(target.id)
      expect(follow).to be_nil
      expect(ActivityPub::DeliveryWorker).to have_enqueued_sidekiq_job(match_json_values(type: 'Follow'), actor.id, target.inbox_url, { 'bypass_availability' => true }).once
      expect(LocalNotificationWorker.jobs).to be_empty
    end

    it 'rejects domain-blocked targets', :aggregate_failures do
      actor.block_domain!(target.domain)

      request_follow

      expect(response).to have_http_status(:forbidden)
      expect(FollowRequests.find_pair(actor.id, target.id)).to be_nil
      expect_no_confirmed_follow
    end
  end

  def request_follow(**params)
    post "/api/v1/accounts/#{target.id}/follow", headers: headers, params: params, as: :json
  end

  def follow
    Follow.find_pair(actor, target)
  end

  def remaining
    RateLimiter.new(actor, family: :follows).to_headers.fetch('X-RateLimit-Remaining')
  end

  def expect_no_confirmed_follow
    expect(follow).to be_nil
    expect(target.reload.followers_count).to eq(0)
    expect_no_follow_jobs
  end

  def expect_no_follow_jobs
    expect(LocalNotificationWorker.jobs).to be_empty
    expect(MergeWorker.jobs).to be_empty
    expect(ActivityPub::DeliveryWorker.jobs).to be_empty
  end
end
