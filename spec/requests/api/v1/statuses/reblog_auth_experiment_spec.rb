# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Opt-in reblog and unreblog authentication', :clean_committed_records, inline_jobs: false, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:statuses') }
  let(:target) { Fabricate(:status, visibility: :public) }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}", 'X-Qsql-Write' => '1' } }

  around do |example|
    ClimateControl.modify(QSQL_REBLOG_AUTH_EXPERIMENT: '1', QSQL_WRITE_EXPERIMENT: '1') { example.run }
  end

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
    target
    headers
  end

  it 'shares one bearer SELECT and reads the owner and tracks last use before the reblog target', :aggregate_failures do
    freeze_time do
      events = request_status_action('reblog')

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(reblog: a_hash_including(id: target.id.to_s, reblogged: true))
      expect_shared_auth(events, %w(RequestToken StatusCreateOwner TrackLastUse))
      trace = events.filter_map { |event| event.payload[:label] || event.payload[:name] }
      expect(trace & ['NativeApiAuthQueries::StatusCreateOwner', 'NativeApiAuthQueries::TrackLastUse', 'NativeReblogReadQueries::Target']).to eq(
        ['NativeApiAuthQueries::StatusCreateOwner', 'NativeApiAuthQueries::TrackLastUse', 'NativeReblogReadQueries::Target']
      )
      expect(events.map(&:name)).not_to include('native.write_spike')
      expect(token.reload).to have_attributes(last_used_at: Time.current, last_used_ip: IPAddr.new('203.0.113.10'))
    end
  end

  it 'shares auth for both stock unreblog branches without re-running last use or the legacy probe', :aggregate_failures do
    boost = ReblogService.new.call(user.account, target)

    events = request_status_action('unreblog')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: target.id.to_s, reblogged: false, reblogs_count: 0)
    expect(events.filter_map { |event| event.payload[:label] }).to include('NativeReblogReadQueries::OwnedBoost')
    expect_shared_auth(events, %w(RequestToken StatusCreateOwner TrackLastUse))
    expect(events.map(&:name)).not_to include('native.write_spike')
    expect(Status.with_discarded.find(boost.id)).to be_discarded
    expect(RemovalWorker).to have_enqueued_sidekiq_job(boost.id).once

    events = request_status_action('unreblog')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: target.id.to_s, reblogged: false, reblogs_count: 1)
    expect(events.filter_map { |event| event.payload[:label] }).to include('NativeReblogReadQueries::OwnedBoost')
    expect_shared_auth(events, %w(RequestToken StatusCreateOwner))
    expect(events.map(&:name)).not_to include('native.write_spike')
    expect(RemovalWorker).to have_enqueued_sidekiq_job(boost.id).once
  end

  it 'keeps the authorization cache when an incoming block commits between policy checks', :aggregate_failures do
    actor_id = user.account_id
    author_id = target.account_id
    reads = 0
    allow(NativeStatusCreationQueries::QuoteBlockingPair).to receive(:call).and_wrap_original do |read, db, **binds|
      result = read.call(db, **binds)
      if binds.values_at(:account_id, :target_account_id) == [author_id, actor_id]
        reads += 1
        if reads == 1
          Thread.new do
            Block.with_connection { Block.create!(account_id: author_id, target_account_id: actor_id) }
          end.value
        end
      end
      result
    end

    request_status_action('reblog')

    expect(reads).to eq(1)
    expect(response).to have_http_status(:ok)
    expect(Block.uncached { Block.exists?(account_id: author_id, target_account_id: actor_id) }).to be(true)
    expect(user.account.statuses.where(reblog_of_id: target.id).count).to eq(1)
  end

  it 'keeps the guarded insert once under the existing reblog lock', :aggregate_failures do
    expect(NativeReblogWriteQueries::InsertGuarded).to receive(:call).once.and_call_original

    request_status_action('reblog')
    expect(response).to have_http_status(:ok)
    boost_id = response.parsed_body.fetch(:id)

    request_status_action('reblog')
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch(:id)).to eq(boost_id)
    expect(user.account.statuses.where(reblog_of_id: target.id).count).to eq(1)
  end

  it 'reads the same bookmark only once when rendering a duplicate boost', :aggregate_failures do
    boost = ReblogService.new.call(user.account, target)
    BookmarkRepository.create_or_find!(account: user.account, status: target)
    expect(BookmarkRepository).to receive(:exists?).with(account_id: user.account.id, status_id: target.id).once.and_call_original

    request_status_action('reblog')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: boost.id.to_s, bookmarked: true, reblog: a_hash_including(bookmarked: true))
  end

  it 'tracks last use in the stock callback order for a revoked bearer', :aggregate_failures do
    token.update!(revoked_at: Time.current)

    events = request_status_action('reblog')

    expect(response).to have_http_status(:unauthorized)
    expect_shared_auth(events, %w(RequestToken StatusCreateOwner TrackLastUse))
    expect(token.reload.last_used_at).to be_present
    expect(user.account.statuses).to be_empty
  end

  it 'runs the stock scope check before any unreblog effect', :aggregate_failures do
    boost = ReblogService.new.call(user.account, target)
    token.update!(scopes: 'read')

    events = request_status_action('unreblog')

    expect(response).to have_http_status(:forbidden)
    expect_shared_auth(events, %w(RequestToken StatusCreateOwner TrackLastUse))
    expect(boost.reload).not_to be_discarded
    expect(RemovalWorker).not_to have_enqueued_sidekiq_job(boost.id)
  end

  it 'reads owner eligibility after the throttle token snapshot', :aggregate_failures do
    token.update!(last_used_at: Time.current)
    account_id = user.account_id
    allow(NativeApiAuth).to receive(:capture_request_token).and_wrap_original do |capture, request, credential, **options|
      capture.call(request, credential, **options).tap do |snapshot|
        next unless snapshot

        # Commit separately so the token cache marker on the request survives.
        Thread.new do
          Account.with_connection { Account.where(id: account_id).update_all(suspended_at: Time.current) }
        end.value
      end
    end

    events = request_status_action('reblog')

    expect(response).to have_http_status(:forbidden)
    expect_shared_auth(events, %w(RequestToken StatusCreateOwner))
    expect(user.account.statuses).to be_empty
  end

  it 'uses the stock per-token throttle before running controller auth', :aggregate_failures do
    travel_to(Time.zone.at(1_800_000_000)) do
      key = "#{Time.now.to_i / 300}:throttle_per_token_api:#{token.id}"
      MastodonRequestThrottle.cache.write(key, 300, 300)

      events = request_status_action('unreblog')

      expect(response).to have_http_status(:too_many_requests)
      expect_shared_auth(events, %w(RequestToken))
      expect(token.reload.last_used_at).to be_nil
    end
  end

  it 'rejects an unknown bearer without another token SELECT', :aggregate_failures do
    events = request_status_action('reblog', request_headers: headers.merge('Authorization' => 'Bearer unknown-reblog-token'))

    expect(response).to have_http_status(:unauthorized)
    expect_shared_auth(events, %w(RequestToken))
  end

  it 'uses stock owner and last-use handling for an app-only bearer without rereading the token', :aggregate_failures do
    token.update!(resource_owner_id: nil)

    events = request_status_action('unreblog')

    expect(response).to have_http_status(:unprocessable_content)
    expect_shared_auth(events, %w(RequestToken))
    expect(token.reload.last_used_at).to be_present
  end

  it 'falls back to a fresh stock token read when the request invalidates the snapshot', :aggregate_failures do
    id = token.id
    allow(NativeApiAuth).to receive(:capture_request_token).and_wrap_original do |capture, request, credential, **options|
      capture.call(request, credential, **options).tap do |snapshot|
        Doorkeeper::AccessToken.where(id:).update_all(revoked_at: Time.current) if snapshot
      end
    end

    events = request_status_action('reblog')

    expect(response).to have_http_status(:unauthorized)
    expect(auth_labels(events)).to eq(%w(RequestToken))
    expect(stock_token_selects(events)).to be_present
    expect(user.account.statuses).to be_empty
  end

  it 'keeps the legacy probe when the auth experiment is disabled', :aggregate_failures do
    events = ClimateControl.modify(QSQL_REBLOG_AUTH_EXPERIMENT: '0') { request_status_action('reblog') }

    expect(response).to have_http_status(:ok)
    expect(auth_labels(events)).to be_empty
    expect(events.map(&:name)).to include('native.write_spike')
  end

  it 'admits a canonical bearer request by default without experiment headers', :aggregate_failures do
    events = ClimateControl.modify(QSQL_REBLOG_AUTH_EXPERIMENT: nil, QSQL_WRITE_EXPERIMENT: nil) do
      request_status_action('reblog', request_headers: headers.except('X-Qsql-Write'))
    end

    expect(response).to have_http_status(:ok)
    expect_shared_auth(events, %w(RequestToken StatusCreateOwner TrackLastUse))
    expect(events.filter_map { |event| event.payload[:label] }).to include('NativeReblogWriteQueries::InsertGuarded')
  end

  it 'leaves absent markers and unsupported transports on stock auth', :aggregate_failures do
    token.update!(scopes: 'read', last_used_at: Time.current)
    requests = [
      { request_headers: headers.except('X-Qsql-Write') },
      { request_headers: headers.merge('Cookie' => 'test=1') },
      { request_headers: headers.merge('X-HTTP-Method-Override' => 'POST') },
      { request_path: "/api/v1/statuses/#{target.id}/reblog?visibility=private" },
      { request_path: "/api/v1/statuses/0#{target.id}/reblog" },
      { request_env: { 'REQUEST_URI' => nil } },
      { params: { visibility: 'unlisted' } },
    ]

    requests.each do |options|
      events = request_status_action('reblog', **options)

      expect(response).to have_http_status(:forbidden)
      expect(auth_labels(events)).to be_empty
      expect(stock_token_selects(events)).to be_present
    end
  end

  def request_status_action(action, request_headers: headers, request_path: "/api/v1/statuses/#{target.id}/#{action}", request_env: {}, params: nil)
    ApplicationRecord.connection_pool.release_connection
    env = { 'REQUEST_URI' => request_path, 'REMOTE_ADDR' => '203.0.113.10' }.merge(request_env)
    capture_notifications(/\A(?:sql\.(?:qsql|active_record)|native\.write_spike)\z/) do
      if params
        post request_path, headers: request_headers, env:, params:, as: :json
      else
        post request_path, headers: request_headers, env:
      end
    end
  end

  def expect_shared_auth(events, labels)
    expect(auth_labels(events)).to eq(labels)
    expect(stock_token_selects(events)).to be_empty
  end

  def auth_labels(events)
    events.filter_map { |event| event.payload[:label]&.delete_prefix('NativeApiAuthQueries::') if event.payload[:label]&.start_with?('NativeApiAuthQueries::') }
  end

  def stock_token_selects(events)
    events.select { |event| event.name == 'sql.active_record' && event.payload[:sql].match?(/\ASELECT "oauth_access_tokens"\.\* FROM "oauth_access_tokens"/) }
  end
end
