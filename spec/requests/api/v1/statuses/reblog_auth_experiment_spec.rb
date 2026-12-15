# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Reblog and unreblog bearer authorization', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:statuses') }
  let(:target) { Fabricate(:status, visibility: :public) }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:token_read) { 'DoorkeeperQueries::AccessTokenQueries::FindByToken' }
  let(:target_read) { 'StatusGraphQueries::FindStatus' }
  let(:boost_read) { 'Reblogs::Queries::OwnedKept' }

  before do
    UserRole.everyone
    target
    headers
  end

  it 'checks and tracks the bearer before reading the reblog target', :aggregate_failures do
    freeze_time do
      labels = request_status_action('reblog')

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(reblog: a_hash_including(id: target.id.to_s, reblogged: true))
      expect(labels.index(token_read)).to be < labels.index(target_read)
      expect(labels.index('DoorkeeperQueries::AccessTokenQueries::UpdateAll')).to be < labels.index(target_read)
      expect(token.reload).to have_attributes(last_used_at: Time.current, last_used_ip: IPAddr.new('203.0.113.10'))
    end
  end

  it 'reuses an existing boost without another insert or distribution and preserves bookmark flags', :aggregate_failures do
    boost = ReblogService.new.call(user.account, target)
    BookmarkRepository.create_or_find!(account: user.account, status: target)

    labels = request_status_action('reblog')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: boost.id.to_s, bookmarked: true, reblog: a_hash_including(bookmarked: true))
    expect(labels).not_to include('StatusGraphQueries::InsertStatus')
    expect(target.reload.reblogs_count).to eq(1)
    expect(DistributionWorker).to have_enqueued_sidekiq_job(boost.id).once
    expect(ActivityPub::DistributionWorker).to have_enqueued_sidekiq_job(boost.id).once
  end

  it 'discards once and reports the current count when asked again before the worker runs', :aggregate_failures do
    boost = ReblogService.new.call(user.account, target)

    labels = request_status_action('unreblog')
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: target.id.to_s, reblogged: false, reblogs_count: 0)
    expect(labels.index(token_read)).to be < labels.index(boost_read)
    expect(Status.find_including_discarded!(boost.id)).to be_discarded

    request_status_action('unreblog')
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: target.id.to_s, reblogged: false, reblogs_count: 1)
    expect(RemovalWorker).to have_enqueued_sidekiq_job(boost.id).once
  end

  it 'rejects reblogging when a block commits between the visibility and boost permission checks', :aggregate_failures do
    actor = user.account
    author = target.account
    caller = Thread.current
    checked = false
    allow(Relationships::Reads::Queries::BlockedBy).to receive(:call).and_wrap_original do |blocked, db, **binds|
      result = blocked.call(db, **binds)
      if !checked && Thread.current.equal?(caller) && binds[:viewer_id] == actor.id && binds[:ids] == [author.id]
        checked = true
        on_separate_database_connection(ApplicationRecord) { author.block!(actor) }
      end
      result
    end

    request_status_action('reblog')

    expect(checked).to be(true)
    expect(response).to have_http_status(:forbidden)
    expect(author).to be_blocking(actor)
    expect(actor).not_to be_reblogged(target)
  end

  it 'tracks last use for a revoked bearer and does not read the target', :aggregate_failures do
    token.update!(revoked_at: Time.current)

    labels = request_status_action('reblog')

    expect(response).to have_http_status(:unauthorized)
    expect(labels).not_to include(target_read, boost_read)
    expect(token.reload.last_used_at).to be_present
    expect(user.account).not_to be_reblogged(target)
  end

  it 'checks write scope before looking up or discarding an existing boost', :aggregate_failures do
    boost = ReblogService.new.call(user.account, target)
    token.update!(scopes: 'read')

    labels = request_status_action('unreblog')

    expect(response).to have_http_status(:forbidden)
    expect(labels).not_to include(boost_read)
    expect(boost.reload).not_to be_discarded
    expect(RemovalWorker).not_to have_enqueued_sidekiq_job
  end

  it 'reads fresh owner eligibility after the throttle authenticates the token', :aggregate_failures do
    owner_id = user.account_id
    after_throttle do
      on_separate_database_connection(ApplicationRecord) { Account.find(owner_id).update!(suspended_at: Time.current) }
    end

    labels = request_status_action('reblog')

    expect(response).to have_http_status(:forbidden)
    expect(@interposed).to be(true)
    expect(labels).not_to include(target_read, boost_read)
  end

  it 'uses per-token throttling before target lookup or last-use tracking', :aggregate_failures do
    travel_to(Time.zone.at(1_800_000_000)) do
      key = "#{Time.now.to_i / 300}:throttle_per_token_api:#{token.id}"
      MastodonRequestThrottle.cache.write(key, 300, 300)

      labels = request_status_action('unreblog')

      expect(response).to have_http_status(:too_many_requests)
      expect(labels).not_to include(target_read, boost_read)
      expect(token.reload.last_used_at).to be_nil
    end
  end

  it 'denies an unknown bearer without reading the target', :aggregate_failures do
    labels = request_status_action('reblog', request_headers: { 'Authorization' => 'Bearer unknown-reblog-token' })

    expect(response).to have_http_status(:unauthorized)
    expect(labels).not_to include(target_read, boost_read)
  end

  it 'tracks last use and denies an app-only bearer without looking up a boost', :aggregate_failures do
    token.update!(resource_owner_id: nil)

    labels = request_status_action('unreblog')

    expect(response).to have_http_status(:unprocessable_content)
    expect(labels).not_to include(target_read, boost_read)
    expect(token.reload.last_used_at).to be_present
  end

  it 'denies a bearer revoked after the throttle but before the controller check', :aggregate_failures do
    after_throttle { token.revoke }

    labels = request_status_action('reblog')

    expect(response).to have_http_status(:unauthorized)
    expect(@interposed).to be(true)
    expect(labels).not_to include(target_read, boost_read)
  end

  it 'keeps alternate route forms, cookies, and parameterized requests under normal bearer rules', :aggregate_failures do
    token.update!(scopes: 'read', last_used_at: Time.current)
    path = "/api/v1/statuses/#{target.id}/reblog"
    variants = [
      { request_headers: headers.merge('Cookie' => 'test=1') },
      { request_headers: headers.merge('X-HTTP-Method-Override' => 'POST') },
      { request_path: "#{path}?visibility=private" },
      { request_path: "/api/v1/statuses/0#{target.id}/reblog" },
      { request_env: { 'REQUEST_URI' => nil } },
      { params: { visibility: 'unlisted' } },
    ]

    variants.each do |options|
      labels = request_status_action('reblog', **options)
      expect(response).to have_http_status(:forbidden)
      expect(labels).not_to include(target_read, boost_read)
    end
  end

  def request_status_action(action, request_headers: headers, request_path: "/api/v1/statuses/#{target.id}/#{action}", request_env: {}, params: nil)
    env = { 'REQUEST_URI' => request_path, 'REMOTE_ADDR' => '203.0.113.10' }.merge(request_env)
    events = capture_notifications('sql.qsql') do
      if params
        post request_path, headers: request_headers, env:, params:, as: :json
      else
        post request_path, headers: request_headers, env:
      end
    end
    events.filter_map { |event| event.payload[:label] }
  end

  def after_throttle
    bucket = "throttle_per_token_api:#{token.id}"
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
      count.call(key, period).tap do
        next if key != bucket || @interposed

        yield
        @interposed = true
      end
    end
  end
end
