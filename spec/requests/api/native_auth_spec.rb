# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native API authentication' do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { Fabricate(:user) }
  let(:application) { Fabricate(:application) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, application:, scopes: 'read:statuses') }

  before do
    allow(NativeApiAuth).to receive(:home_request?).and_wrap_original do |predicate, request|
      !@force_stock_auth && predicate.call(request)
    end
  end

  it 'keeps the Everyone snapshot separate from explicit role changes' do
    owner = Fabricate(:user, role: nil)
    row = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NativeApiAuthQueries::StatusCreateOwner.call(db, owner_id: owner.id)
    end
    viewer = NativeApiAuth::RequestOwner.from_row(row, direct: true, lazy_everyone: false)
    everyone = viewer.role
    assigned = Fabricate(:user_role)

    viewer.role = assigned
    expect(viewer.role).to eq(assigned)
    viewer.role_id = nil
    expect(viewer.role).to equal(everyone)
  end

  def request_with_auth(path, token = nil, native: false, stock: false, headers: {})
    @force_stock_auth = stock
    request_headers = { 'Accept' => 'application/json' }
    request_headers['Authorization'] = "Bearer #{token.token}" if token
    request_headers.merge!(headers)
    request_headers['X-Qsql-Native-Auth'] = '1' if native
    events = []
    observer = ->(*args) { events << args.last.fetch(:path) }
    ActiveSupport::Notifications.subscribed(observer, 'native.api_auth') { get path, headers: request_headers }
    [response.status, response.body, response.headers.slice('Link', 'WWW-Authenticate', 'Cache-Control'), events]
  end

  def revoke_after_bucket_charge
    bucket = "throttle_per_token_api:#{token.id}"
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
      count.call(key, period).tap { token.update_column(:revoked_at, Time.current) if key == bucket }
    end
  end

  def token_selects(&block)
    capture_notifications(/\Asql\.(active_record|qsql)\z/, &block).filter_map do |event|
      event.name if !event.payload[:cached] && event.payload.fetch(:sql).match?(/\bSELECT\b.*\bFROM "?oauth_access_tokens"?\s/m)
    end
  end

  # Both normal Doorkeeper and the batched auth query use qsql. Distinguish
  # them by statement, not by the database driver that sent it.
  def expect_doorkeeper_reads(&block)
    selects = capture_notifications(/\Asql\.(active_record|qsql)\z/, &block).select do |event|
      !event.payload[:cached] && event.payload.fetch(:sql).match?(/\bSELECT\b.*\bFROM "?oauth_access_tokens"?\s/m)
    end
    labels = selects.map { |event| event.payload[:label] }
    expect(labels.count('DoorkeeperQueries::AccessTokenQueries::FindByToken')).to eq(2)
    expect(labels).to all(start_with('DoorkeeperQueries::AccessTokenQueries::'))
  end

  it 'preloads the bearer owner and its explicit 2FA role without changing authorization' do
    role = Fabricate(:user_role, require_2fa: true)
    user.update_column(:role_id, role.id)
    path = '/api/v1/timelines/home'
    stock = request_with_auth(path, token, stock: true)
    native = request_with_auth(path, token, native: true)
    expect(stock.first).to eq(403)
    expect(native).to eq(stock.first(3) + [[:native]])

    Fabricate(:webauthn_credential, user_id: user.id)
    stock = request_with_auth(path, token, stock: true)
    native = request_with_auth(path, token, native: true)
    expect(stock.first).to eq(200)
    expect(native).to eq(stock.first(3) + [[:native]])
  end

  it 'checks 2FA against the current controller-phase POST owner', :aggregate_failures do
    role = Fabricate(:user_role, require_2fa: true)
    user.update!(role: role)
    token.update!(scopes: 'write:statuses')
    headers = { 'Authorization' => "Bearer #{token.token}" }

    events = capture_notifications('sql.qsql') do
      post '/api/v1/statuses', headers: headers, params: { status: 'Two factor required' }
    end

    expect(response).to have_http_status(:forbidden)
    expect(token.reload.last_used_at).to be_present
    labels = events.map { |event| event.payload[:label] }
    expect(labels).to include('NativeApiAuthQueries::Lookup')
    expect(labels).not_to include('NativeApiAuthQueries::FindApplication', 'DoorkeeperQueries::ApplicationQueries::Find')

    Fabricate(:webauthn_credential, user_id: user.id)
    post '/api/v1/statuses', headers: headers, params: { status: 'Two factor enrolled' }
    expect(response).to have_http_status(:ok)
  end

  it 'loads the plain POST application after authorization and renders the registered application', :aggregate_failures do
    token.update!(scopes: 'write:statuses')
    application.update!(name: 'Status API client')
    headers = { 'Authorization' => "Bearer #{token.token}" }

    events = capture_notifications('sql.qsql') do
      post '/api/v1/statuses', headers: headers, params: { status: 'Posted from a client' }
    end

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:application]).to include(name: 'Status API client')
    expect(Status.account_feed_statuses(user.account.id, limit: 2).sole.application_id).to eq(application.id)
    labels = events.map { |event| event.payload[:label] }
    expect(labels).to include('DoorkeeperQueries::ApplicationQueries::Find')
    expect(labels.index('NativeApiAuthQueries::Lookup')).to be < labels.index('DoorkeeperQueries::ApplicationQueries::Find')
  end

  it 'keeps POST query credentials on the stock token path' do
    token.update!(scopes: 'write:statuses', last_used_at: Time.current)

    events = capture_notifications('sql.qsql') do
      post "/api/v1/statuses?#{URI.encode_www_form(access_token: token.token)}", params: { status: 'Query credential' }
    end

    expect(response).to have_http_status(:ok)
    expect(events.map { |event| event.payload[:label] }).not_to include('NativeApiAuthQueries::Discriminator', 'NativeApiAuthQueries::Lookup')
  end

  it 'rejects a fresh ownerless POST without a second owner lookup', :aggregate_failures do
    token.update!(resource_owner_id: nil, scopes: 'write:statuses')

    events = capture_notifications('sql.qsql') do
      post '/api/v1/statuses', headers: { 'Authorization' => "Bearer #{token.token}" }, params: { status: 'No owner' }
    end

    expect(response).to have_http_status(:unprocessable_content)
    labels = events.map { |event| event.payload[:label] }
    expect(labels).to include('NativeApiAuthQueries::Discriminator', 'NativeApiAuthQueries::Lookup')
    expect(labels).not_to include('NativeApiAuthQueries::StatusCreateOwner')
  end

  it 'rechecks the ownerless POST token after Rack has classified it' do
    token.update!(resource_owner_id: nil, scopes: 'write:statuses', last_used_at: Time.current)
    allow(NativeApiAuth).to receive(:discriminator).and_wrap_original do |lookup, credential|
      lookup.call(credential).tap { token.update_column(:revoked_at, Time.current) }
    end

    post '/api/v1/statuses', headers: { 'Authorization' => "Bearer #{token.token}" }, params: { status: 'Do not accept a revoked token' }

    expect(response).to have_http_status(:unauthorized)
    expect(Status.kept_count_for_account(user.account.id)).to eq(0)
  end

  it 'uses the existing application serializer for ownerless credentials' do
    token.update!(resource_owner_id: nil)
    path = '/api/v1/apps/verify_credentials'
    stock = request_with_auth(path, token, stock: true)
    native = request_with_auth(path, token, native: true)
    expect(stock.first).to eq(200)
    expect(native).to eq(stock.first(3) + [[:native]])
  end

  it 'cannot turn an ambiguous credential into a native login' do
    path = "/api/v1/timelines/home?#{URI.encode_www_form(access_token: token.token)}"
    stock = request_with_auth(path, token, stock: true)
    native = request_with_auth(path, token, native: true)
    expect(stock.first).to eq(401)
    expect(native).to eq(stock.first(3) + [[:fallback]])
  end

  it 'uses separate qsql token reads for ordinary and traced home requests' do
    path = '/api/v1/timelines/home'
    token.update!(last_used_at: Time.current)

    # Neither throttle classification nor authorization uses the AR query cache.
    [false, true].each do |native|
      Doorkeeper::AccessToken.cache do
        expect(token_selects { expect(request_with_auth(path, token, native:).first).to eq(200) }).to eq(%w(sql.qsql sql.qsql))
      end
    end
  end

  it 'leaves scope checks and unknown or revoked token errors to Doorkeeper' do
    path = '/api/v1/timelines/home'
    token.update!(scopes: 'write:statuses')
    stock = request_with_auth(path, token, stock: true)
    expect(stock.first).to eq(403)
    expect(request_with_auth(path, token, native: true)).to eq(stock.first(3) + [[:native]])

    token.update!(revoked_at: Time.current)
    stock = request_with_auth(path, token, stock: true)
    expect(stock.first).to eq(401)
    expect(request_with_auth(path, token, native: true)).to eq(stock.first(3) + [[:native]])

    headers = { 'Authorization' => 'Bearer a-nonexistent-token' }
    stock = request_with_auth(path, stock: true, headers:)
    expect(stock.first).to eq(401)
    expect(request_with_auth(path, native: true, headers:)).to eq(stock.first(3) + [[:native]])
  end

  it 'rejects a suspended account even when its bearer token is still valid' do
    user.account.update!(suspended_at: Time.current)
    path = '/api/v1/timelines/home'
    stock = request_with_auth(path, token, stock: true)
    expect(stock.first).to eq(403)
    expect(request_with_auth(path, token, native: true)).to eq(stock.first(3) + [[:native]])
  end

  it 'sees revocation after MastodonRequestThrottle classified the token when the controller reads it again' do
    path = '/api/v1/timelines/home'
    revoke_after_bucket_charge

    stock = request_with_auth(path, token, stock: true)
    expect(stock.first).to eq(401)
    token.update_column(:revoked_at, nil)
    expect(request_with_auth(path, token, native: true)).to eq(stock.first(3) + [[:native]])
  end

  it 'rechecks a context credential after Rack classifies it' do
    status = Fabricate(:status, account: user.account)
    path = "/api/v1/statuses/#{status.id}/context"
    expect(request_with_auth(path, token).first).to eq(200)

    allow(NativeApiAuth).to receive(:discriminator).and_wrap_original do |lookup, credential|
      lookup.call(credential).tap { token.update_column(:revoked_at, Time.current) }
    end

    expect(request_with_auth(path, token).first).to eq(401)
  end

  it 'rechecks an account timeline credential after Rack classifies it' do
    path = "/api/v1/accounts/#{user.account.id}/statuses"
    expect(request_with_auth(path, token).first).to eq(200)

    revoke_after_bucket_charge

    expect(request_with_auth(path, token).first).to eq(401)
  end

  it 'rechecks public and hashtag timeline credentials after Rack classifies them' do
    tag = Fabricate(:tag)
    paths = ['/api/v1/timelines/public', "/api/v1/timelines/tag/#{tag.name}"]
    paths.each { |path| expect(request_with_auth(path, token).first).to eq(200) }

    allow(NativeApiAuth).to receive(:discriminator).and_wrap_original do |lookup, credential|
      lookup.call(credential).tap { token.update_column(:revoked_at, Time.current) }
    end

    paths.each do |path|
      token.update_column(:revoked_at, nil)
      expect(request_with_auth(path, token).first).to eq(401)
    end
  end

  it 'uses stock context authentication when a read replica is configured', :aggregate_failures do
    status = Fabricate(:status, account: user.account)
    path = "/api/v1/statuses/#{status.id}/context"
    allow(DatabaseHelper).to receive(:replica_enabled?).and_return(true)

    bearer = token
    expect_doorkeeper_reads { expect(request_with_auth(path, bearer).first).to eq(200) }
  end

  it 'authorizes context client credentials without granting a viewer' do
    token.update!(resource_owner_id: nil)
    status = Fabricate(:status, account: user.account)
    path = "/api/v1/statuses/#{status.id}/context"

    expect(request_with_auth(path, token).first).to eq(200)
    StatusFixture.write_row(status, visibility: :private)
    expect(request_with_auth(path, token).first).to eq(404)
    token.update!(scopes: 'write:statuses')
    expect(request_with_auth(path, token).first).to eq(403)
  end

  it 'keeps grouped notification authorization fresh after the throttle read' do
    token.update!(scopes: 'read:notifications', last_used_at: Time.current)
    path = '/api/v2/notifications'

    expect(token_selects { expect(request_with_auth(path, token).first).to eq(200) }).to eq(%w(sql.qsql sql.qsql))
    token.update!(resource_owner_id: nil)
    expect(request_with_auth(path, token).first).to eq(422)

    allow(NativeApiAuth).to receive(:discriminator).and_wrap_original do |lookup, credential|
      lookup.call(credential).tap { token.update_column(:revoked_at, Time.current) }
    end

    expect(request_with_auth(path, token).first).to eq(401)
    expect(request_with_auth('/api/v2/notifications/unread_count', token).first).to eq(401)
  end

  it 'sees an ownerless token revoked after throttle classification' do
    token.update!(resource_owner_id: nil)
    path = '/api/v1/timelines/home'
    expect(request_with_auth(path, token).first).to eq(422)

    allow(NativeApiAuth).to receive(:discriminator).and_wrap_original do |lookup, credential|
      lookup.call(credential).tap { token.update_column(:revoked_at, Time.current) }
    end

    expect(request_with_auth(path, token).first).to eq(401)
  end

  it 'uses the same token bucket and 429 response before the controller' do
    path = '/api/v1/timelines/home'
    travel_to(Time.zone.at(1_800_000_000)) do
      MastodonRequestThrottle.cache.write("#{Time.now.to_i / 300}:throttle_per_token_api:#{token.id}", 300, 300)
      rate_limit_headers = %w(X-RateLimit-Limit X-RateLimit-Remaining X-RateLimit-Reset)
      stock = request_with_auth(path, token, stock: true)
      stock_headers = response.headers.values_at(*rate_limit_headers)
      expect(stock.first).to eq(429)
      expect(stock_headers).to eq(['300', '0', (Time.now.utc + 300).iso8601(6)])

      expect(request_with_auth(path, token, native: true)).to eq(stock)
      expect(response.headers.values_at(*rate_limit_headers)).to eq(stock_headers)
    end
  end

  it 'does no token lookup for a public emoji request without credentials' do
    path = '/api/v1/custom_emojis'
    stock = request_with_auth(path, stock: true)
    expect(stock.first).to eq(200)
    expect(token_selects { expect(request_with_auth(path, native: true)).to eq(stock.first(3) + [[:fallback]]) }).to be_empty
  end

  it 'keeps guest and cookie-only emoji requests on stock auth on restricted instances' do
    path = '/api/v1/custom_emojis'
    ClimateControl.modify DISALLOW_UNAUTHENTICATED_API_ACCESS: 'true' do
      stock = request_with_auth(path, stock: true)
      expect(stock.first).to eq(401)
      expect(token_selects { expect(request_with_auth(path, native: true)).to eq(stock.first(3) + [[:fallback]]) }).to be_empty

      sign_in user
      stock = request_with_auth(path, stock: true)
      expect(stock.first).to eq(200)
      expect(token_selects { expect(request_with_auth(path, native: true)).to eq(stock.first(3) + [[:fallback]]) }).to be_empty
      expect(request.get_header('HTTP_COOKIE')).to include('_session_id=')
      expect(request.authorization).to be_nil
    end
  end

  it 'uses stock Doorkeeper when a fallback secret strategy is configured' do
    allow(Doorkeeper.configuration).to receive(:token_secret_fallback_strategy).and_return(Doorkeeper::SecretStoring::Plain)
    path = '/api/v1/timelines/home'
    stock = request_with_auth(path, token, stock: true)
    expect(stock.first).to eq(200)
    expect(request_with_auth(path, token, native: true)).to eq(stock.first(3) + [[:fallback]])
  end

  describe 'committed account show authentication', :clean_committed_records, use_transactional_tests: false do
    let(:account_path) { "/api/v1/accounts/#{user.account_id}" }

    before { token.update!(scopes: 'read:accounts', last_used_at: Time.current) }

    it 'does separate throttle and controller reads and preserves the auth tracing override' do
      stock = request_with_auth(account_path, token, stock: true)
      expect(stock.first).to eq(200)
      events = capture_notifications(/\Asql\.qsql\z/) do
        expect(token_selects { expect(request_with_auth(account_path, token).first(3)).to eq(stock.first(3)) }).to eq(%w(sql.qsql sql.qsql))
      end
      labels = events.map { |event| event.payload[:label] }
      expect(labels).to include('DoorkeeperQueries::AccessTokenQueries::FindByToken', 'NativeApiAuthQueries::Lookup')
      expect(labels).not_to include('UserQueries::Find', 'AccountQueries::Find')
      expect(request_with_auth(account_path, token, native: true)).to eq(stock.first(3) + [[:native]])
    end

    it 'rechecks account show authorization after classifying the throttle bucket' do
      revoke_after_bucket_charge

      expect(request_with_auth(account_path, token).first).to eq(401)
    end

    it 'requires read or read:accounts and keeps app-only tokens on stock authorization semantics' do
      token.update!(scopes: 'write:statuses')
      expect(request_with_auth(account_path, token).first).to eq(403)

      token.update!(resource_owner_id: nil, scopes: 'read')
      expect(request_with_auth(account_path, token).first).to eq(200)
      ClimateControl.modify DISALLOW_UNAUTHENTICATED_API_ACCESS: 'true' do
        expect(request_with_auth(account_path, token).first).to eq(401)
      end
    end

    it 'keeps cookie, query, noncanonical and replica requests off the default auth path' do
      requests = {
        account_path => { 'Cookie' => 'session-probe=present' },
        "#{account_path}?format=json" => {},
        "#{account_path}/" => {},
      }
      requests.each do |path, request_headers|
        expect_doorkeeper_reads { expect(request_with_auth(path, token, headers: request_headers).first).to eq(200) }
      end

      allow(DatabaseHelper).to receive(:replica_enabled?).and_return(true)
      expect_doorkeeper_reads { expect(request_with_auth(account_path, token).first).to eq(200) }
    end

    it 'uses the unchanged per-token bucket and 429 headers' do
      travel_to(Time.zone.at(1_800_000_000)) do
        MastodonRequestThrottle.cache.write("#{Time.now.to_i / 300}:throttle_per_token_api:#{token.id}", 300, 300)
        rate_headers = %w(X-RateLimit-Limit X-RateLimit-Remaining X-RateLimit-Reset)
        stock = request_with_auth(account_path, token, stock: true)
        expected = response.headers.values_at(*rate_headers)
        expect(stock.first).to eq(429)
        expect(expected).to eq(['300', '0', (Time.now.utc + 300).iso8601(6)])

        expect(request_with_auth(account_path, token)).to eq(stock)
        expect(response.headers.values_at(*rate_headers)).to eq(expected)
      end
    end
  end

  describe 'committed token effects', :clean_committed_records, use_transactional_tests: false do
    it 'materializes the missing Everyone role at a POST role read', :aggregate_failures do
      user.update_column(:role_id, nil)
      token.update!(scopes: 'write:statuses')
      id = UserRole::EVERYONE_ROLE_ID
      saved = UserRole.lookup(id)&.attributes
      UserRole.delete(id)
      stock = UserRole.everyone.attributes.except('created_at', 'updated_at')
      UserRole.delete(id)

      events = capture_notifications('sql.qsql') do
        post '/api/v1/statuses', headers: { 'Authorization' => "Bearer #{token.token}" }, params: { status: 'Needs the default role' }
      end

      expect(response).to have_http_status(:ok)
      expect(events.map { |event| event.payload[:label] }).to include('NativeApiAuthQueries::InsertEveryone')
      expect(UserRole.find(id).attributes.except('created_at', 'updated_at')).to eq(stock)
    ensure
      UserRole.upsert(saved) if saved
    end

    it 'creates a missing everyone role with the stock attributes when first needed', :aggregate_failures do
      user.update_column(:role_id, nil)
      credential = token
      id = UserRole::EVERYONE_ROLE_ID
      saved = UserRole.lookup(id)&.attributes
      UserRole.delete(id)
      stock = UserRole.everyone.attributes.except('created_at', 'updated_at')
      UserRole.delete(id)

      events = capture_notifications('sql.qsql') do
        expect(request_with_auth('/api/v1/timelines/home', credential).first).to eq(200)
      end
      expect(events.map { |event| event.payload[:label] }).to include('NativeApiAuthQueries::InsertEveryone')
      expect(UserRole.find(id).attributes.except('created_at', 'updated_at')).to eq(stock)
    ensure
      UserRole.upsert(saved) if saved
    end

    it 'tracks an overdue revoked POST before rejecting it and enqueues no post' do
      travel_to(Time.zone.at(1_800_000_000)) do
        token.update!(scopes: 'write:statuses', revoked_at: 2.days.ago, last_used_at: 25.hours.ago, last_used_ip: '192.0.2.10')
        channel = "timeline:access_token:#{token.id}"
        allow(redis).to receive(:publish).and_call_original
        allow(redis).to receive(:publish).with(channel, { event: :kill }.to_json) do
          expect(token.reload.last_used_at).to eq(Time.current)
          expect(token.last_used_ip.to_s).to eq('2001:db8::21')
        end

        events = capture_notifications('sql.qsql') do
          post '/api/v1/statuses', params: { status: 'Do not publish' },
                                   headers: { 'Authorization' => "Bearer #{token.token}", 'REMOTE_ADDR' => '2001:db8::21' }
        end

        expect(response).to have_http_status(:unauthorized)
        expect(events.map { |event| event.payload[:label] }).to include('NativeApiAuthQueries::TrackLastUse')
        expect(Status.kept_count_for_account(user.account.id)).to eq(0)
        expect(redis).to have_received(:publish).with(channel, { event: :kill }.to_json).once
      end
    end

    it 'commits overdue tracking for a revoked token before publishing the disconnect', :aggregate_failures do
      travel_to(Time.zone.at(1_800_000_000)) do
        token.update!(revoked_at: 2.days.ago, last_used_at: 24.hours.ago, last_used_ip: '192.0.2.10')
        channel = "timeline:access_token:#{token.id}"
        headers = { 'REMOTE_ADDR' => '2001:db8::21' }
        allow(redis).to receive(:publish).and_call_original
        allow(redis).to receive(:publish).with(channel, { event: :kill }.to_json) do
          expect(token.reload.last_used_at).to eq(Time.current)
          expect(token.last_used_ip.to_s).to eq('2001:db8::21')
        end

        expect(request_with_auth('/api/v1/timelines/home', token, headers:).first).to eq(401)
        expect(token.reload.last_used_at).to eq(24.hours.ago)
        expect(redis).not_to have_received(:publish).with(channel, anything)

        travel(1.second)
        events = capture_notifications('sql.qsql') do
          expect(request_with_auth('/api/v1/timelines/home', token, headers:).first).to eq(401)
        end
        expect(events.map { |event| event.payload[:label] }).to include('NativeApiAuthQueries::TrackLastUse')
        expect(redis).to have_received(:publish).with(channel, { event: :kill }.to_json).once
      end
    end
  end

  it 'tracks an expired token only after the strict daily cutoff, even though authorization fails' do
    now = Time.current.change(usec: 0)
    travel_to(now) do
      token.update!(created_at: 1.hour.ago, expires_in: 60, last_used_at: 24.hours.ago, last_used_ip: '192.0.2.10')
      path = '/api/v1/timelines/home'
      [false, true].each do |native|
        frozen_time, ip = token.reload.attributes.values_at('last_used_at', 'last_used_ip')
        expect(request_with_auth(path, token, native:, headers: { 'REMOTE_ADDR' => '192.0.2.20' }).first).to eq(401)
        expect(token.reload.attributes.values_at('last_used_at', 'last_used_ip')).to eq([frozen_time, ip])
      end
      travel(1.second)
      expect(request_with_auth(path, token, native: true, headers: { 'REMOTE_ADDR' => '192.0.2.20' }).first).to eq(401)
      expect(token.reload.last_used_at).to eq(Time.current)
      expect(token.last_used_ip.to_s).to eq('192.0.2.20')
    end
  end
end
