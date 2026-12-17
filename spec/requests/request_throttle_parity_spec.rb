# frozen_string_literal: true

require 'rails_helper'

# Run this file unchanged on stock (0406ba23) first, then on the candidate:
# bundle exec rspec spec/requests/request_throttle_parity_spec.rb
# The copied deck can live outside spec/requests in the receipt workspace.
RSpec.describe 'Request throttle parity', type: :request do # rubocop:disable RSpecRails/InferredSpecType
  let(:middleware) do
    Rails.application.middleware.map(&:klass).find do |klass|
      %w(Rack::Attack MastodonRequestThrottle).include?(klass.name)
    end
  end
  let(:probe) { middleware.new(->(_env) { [204, {}, []] }) }
  let(:redis_namespace) { "request-throttle-parity:#{SecureRandom.hex(8)}" }
  let(:redis_store) { ActiveSupport::Cache::RedisCacheStore.new(redis: RedisConnection.pool, namespace: redis_namespace) }
  let(:boundary) { Time.utc(2027, 1, 15, 8) } # An exact boundary for all stock periods.
  let(:remote_ip) { '192.0.2.10' }
  let(:owner) { Fabricate(:user) }
  let(:owner_id) { owner.id }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: owner_id) }
  let(:token_id) { token.id }
  let(:warden) { instance_double(Warden::Proxy, user: owner) }
  let(:email) { 'throttle@example.org' }
  let(:email_params) { { 'user' => { 'email' => 'T.hrottle+test@EXAMPLE.ORG' } } }
  let(:attempt_session) { { attempt_user_id: owner_id } }

  around do |example|
    cache = middleware.cache
    original_store = cache.store
    cache.store = redis_store
    I18n.with_locale(:en) { example.run }
  ensure
    cache.store = original_store if cache
    redis_store.clear
  end

  # Use the real request parsing, classifiers and responders, but don't run
  # controllers for destructive endpoints (e.g. delete, sign-up and password reset).
  def rack_request(method, path, bearer: nil, params: nil, warden: nil, session: nil, ip: remote_ip, **options)
    env = Rack::MockRequest.env_for(path, options.merge(:method => method, :params => params, 'REMOTE_ADDR' => ip))
    env['HTTP_AUTHORIZATION'] = "Bearer #{bearer.token}" if bearer
    env['warden'] = warden if warden
    env['rack.session'] = session if session
    status, headers, body = probe.call(env)
    [Rack::MockResponse.new(status, headers, body), env]
  end

  def raw_counter_key(rule, discriminator, period, at: Time.current)
    "#{redis_namespace}:rack::attack:#{at.to_i / period}:#{rule}:#{discriminator}"
  end

  def raw_counter(key)
    RedisConnection.with { |client| client.get(key)&.to_i }
  end

  def counter_ttl(key)
    RedisConnection.with { |client| client.ttl(key) }
  end

  def notifications(&block)
    capture_notifications(/\A(?:\w+\.rack_attack|rack\.attack)\z/, &block)
  end

  def expect_rejection_events(events, type, env)
    expect(events.map(&:name)).to eq(["#{type}.rack_attack", 'rack.attack'])
    expect(events.map { |event| event.payload.fetch(:request).env }).to all(be(env))
  end

  def expect_rate_headers(headers, limit:, remaining:, resets_at:)
    expect(headers['X-RateLimit-Limit']).to eq(limit.to_s)
    expect(headers['X-RateLimit-Remaining']).to eq(remaining.to_s)
    expect(headers['X-RateLimit-Reset']).to eq(resets_at.iso8601(6))
  end

  def expect_throttled(result, events, rule:, discriminator:, limit:, period:, resets_at:)
    reply, env = result
    match_data = { discriminator:, limit:, period:, count: limit + 1, epoch_time: Time.now.to_i }

    expect(reply.status).to eq(429)
    expect(reply.headers['Content-Type']).to eq('application/json')
    expect(reply.headers['Retry-After']).to be_nil
    expect(JSON.parse(reply.body)).to eq('error' => I18n.t('errors.429'))
    expect_rate_headers(reply.headers, limit:, remaining: 0, resets_at:)
    expect(env).to include(
      'rack.attack.matched' => rule,
      'rack.attack.match_type' => :throttle,
      'rack.attack.match_discriminator' => discriminator,
      'rack.attack.match_data' => match_data
    )
    expect(env.fetch('rack.attack.throttle_data').fetch(rule)).to eq(match_data)
    expect_rejection_events(events, :throttle, env)
  end

  shared_examples 'a fixed-window throttle' do |rule, limit, period, key, method, path, options|
    let(:discriminator) { public_send(key).to_s }
    let(:request_options) { (options || {}).transform_values { |value| public_send(value) } }
    let(:old_key) { raw_counter_key(rule, discriminator, period, at: boundary) }

    def expect_admitted(result, rule, count)
      reply, env = result
      expect(reply.status).to eq(204)
      expect(env.fetch('rack.attack.throttle_data').fetch(rule)).to include(count:)
      expect(env).to include('rack.attack.called' => true)
      expect(env).to_not have_key('rack.attack.matched')
    end

    it 'creates a raw Redis counter with the fixed-window expiry', :aggregate_failures do
      travel_to(boundary + 11) do
        expect(raw_counter(old_key)).to be_nil
        expect_admitted(rack_request(method, path, **request_options), rule, 1)
        expect(raw_counter(old_key)).to eq(1)
        # Redis uses real time, independent of travel_to. Allow a little elapsed time.
        expect(counter_ttl(old_key)).to be_between(period - 15, period - 10)
      end
    end

    it 'admits the limit, rejects the first excess request, and rolls over at the boundary', :aggregate_failures do
      # Seed a raw counter as if written by the prior deployment, not via the
      # middleware under test. Changing Ruby's time does not expire Redis keys.
      RedisConnection.with { |client| client.set(old_key, limit - 1, ex: period) }
      resets_at = boundary + period

      travel_to(resets_at - 1) do
        expect_admitted(rack_request(method, path, **request_options), rule, limit)
        expect(raw_counter(old_key)).to eq(limit)

        result = nil
        events = notifications { result = rack_request(method, path, **request_options) }
        expect_throttled(result, events, rule:, discriminator:, limit:, period:, resets_at:)
        expect(raw_counter(old_key)).to eq(limit + 1)
        expect(counter_ttl(old_key)).to be > 2 # Incrementing must not replace a live TTL.
      end

      travel_to(resets_at) do
        expect_admitted(rack_request(method, path, **request_options), rule, 1)
        expect(raw_counter(raw_counter_key(rule, discriminator, period))).to eq(1)
        expect(raw_counter(old_key)).to eq(limit + 1)
      end
    end
  end

  # Name, limit, period (seconds), discriminator, verb, path, and lazy request options.
  def self.throttle_cases
    [
      ['throttle_authenticated_api', 1_500, 300, :owner_id, :get, '/api/v2/instance', { bearer: :token }],
      ['throttle_per_token_api', 300, 300, :token_id, :get, '/api/v2/instance', { bearer: :token }],
      ['throttle_unauthenticated_api', 300, 300, :remote_ip, :get, '/api/v2/instance'],
      ['throttle_api_media', 30, 1_800, :owner_id, :post, '/api/v2/media', { bearer: :token }],
      ['throttle_media_proxy', 30, 600, :remote_ip, :get, '/media_proxy/42'],
      ['throttle_api_sign_up', 5, 1_800, :remote_ip, :post, '/api/v1/accounts'],
      ['throttle_authenticated_paging', 300, 900, :owner_id, :get, '/api/v2/instance?min_id=123', { bearer: :token }],
      ['throttle_unauthenticated_paging', 300, 900, :remote_ip, :get, '/explore?max_id=42'],
      ['throttle_api_delete', 30, 1_800, :owner_id, :delete, '/api/v1/statuses/42', { bearer: :token }],
      ['throttle_oauth_application_registrations/ip', 5, 600, :remote_ip, :post, '/api/v1/apps'],
      ['throttle_sign_up_attempts/ip', 25, 300, :remote_ip, :post, '/auth.html'],
      ['throttle_password_resets/ip', 25, 300, :remote_ip, :post, '/auth/password.html'],
      ['throttle_password_resets/email', 5, 1_800, :email, :post, '/auth/password', { params: :email_params }],
      ['throttle_email_confirmations/ip', 25, 300, :remote_ip, :post, '/auth/confirmation.html'],
      ['throttle_email_confirmations/email', 5, 1_800, :email, :post, '/auth/confirmation', { params: :email_params }],
      ['throttle_auth_setup/email', 5, 600, :email, :patch, '/auth/setup.html', { params: :email_params }],
      ['throttle_auth_setup/account', 5, 600, :owner_id, :put, '/auth/setup', { warden: :warden }],
      ['throttle_login_attempts/ip', 25, 300, :remote_ip, :post, '/auth/sign_in.html'],
      ['throttle_login_attempts/email', 25, 3_600, :email, :post, '/auth/sign_in', { params: :email_params }],
      ['throttle_password_change/account', 10, 600, :owner_id, :patch, '/auth/password.html', { warden: :warden }],
      ['throttle_api_delete', 30, 1_800, :owner_id, :post, '/api/v1/statuses/42/unreblog', { bearer: :token }],
      ['throttle_email_confirmations/email', 5, 1_800, :owner_id, :post, '/api/v1/emails/confirmations', { bearer: :token }],
      ['throttle_login_attempts/email', 25, 3_600, :owner_id, :post, '/auth/sign_in', { params: :email_params, session: :attempt_session }],
    ]
  end

  throttle_cases.each do |rule, limit, period, key, method, path, options|
    context "with #{rule} on #{method.upcase} #{path} (#{key})" do
      it_behaves_like 'a fixed-window throttle', rule, limit, period, key, method, path, options
    end
  end

  it 'covers every configured throttle in declaration order' do
    expect(middleware.throttles.keys).to eq(self.class.throttle_cases.map(&:first).uniq)
  end

  def rule_counts(env)
    env.fetch('rack.attack.throttle_data', {}).transform_values { |data| data.fetch(:count) }
  end

  it 'shares an owner counter across tokens while each token has its own counter', :aggregate_failures do
    second_token = Fabricate(:accessible_access_token, resource_owner_id: owner_id)
    travel_to(boundary) do
      _, first = rack_request(:get, '/api/v2/instance', bearer: token)
      _, second = rack_request(:get, '/api/v2/instance', bearer: second_token, ip: '192.0.2.11')
      _, guest = rack_request(:get, '/api/v2/instance')

      expect(rule_counts(first)).to eq('throttle_authenticated_api' => 1, 'throttle_per_token_api' => 1)
      expect(rule_counts(second)).to eq('throttle_authenticated_api' => 2, 'throttle_per_token_api' => 1)
      expect(rule_counts(guest)).to eq('throttle_unauthenticated_api' => 1)
    end
  end

  it 'stops at the first exceeded rule without incrementing a later rule', :aggregate_failures do
    owner_key = raw_counter_key('throttle_authenticated_api', owner_id, 300, at: boundary)
    token_key = raw_counter_key('throttle_per_token_api', token_id, 300, at: boundary)
    RedisConnection.with do |client|
      client.set(owner_key, 1_500, ex: 300)
      client.set(token_key, 300, ex: 300)
    end

    travel_to(boundary) do
      reply, env = rack_request(:get, '/api/v2/instance', bearer: token)

      expect(reply.status).to eq(429)
      expect(env['rack.attack.matched']).to eq('throttle_authenticated_api')
      expect(rule_counts(env)).to eq('throttle_authenticated_api' => 1_501)
      expect(raw_counter(token_key)).to eq(300)
    end
  end

  it 'applies both the per-token and guest counters to an ownerless token' do
    app_token = Fabricate(:accessible_access_token, resource_owner_id: nil)
    _, env = rack_request(:get, '/api/v2/instance', bearer: app_token)

    expect(rule_counts(env)).to eq('throttle_per_token_api' => 1, 'throttle_unauthenticated_api' => 1)
  end

  it 'uses the forwarded remote IPv6 subnet rather than the immediate peer for guest counters', :aggregate_failures do
    travel_to(boundary) do
      ['2001:db8:1:2::10', '2001:db8:1:2::11', '2001:db8:1:3::10'].each do |forwarded_ip|
        rack_request(:get, '/api/v2/instance', 'action_dispatch.remote_ip' => forwarded_ip)
      end

      expect(raw_counter(raw_counter_key('throttle_unauthenticated_api', '2001:db8:1:2::', 300))).to eq(2)
      expect(raw_counter(raw_counter_key('throttle_unauthenticated_api', '2001:db8:1:3::', 300))).to eq(1)
      expect(raw_counter(raw_counter_key('throttle_unauthenticated_api', remote_ip, 300))).to be_nil
    end
  end

  it 'uses the full mounted path for API classification and recognizes paging on web paths', :aggregate_failures do
    travel_to(boundary) do
      _, api = rack_request(:get, '/v2//instance/?since_id=42', script_name: '/api')
      _, web = rack_request(:get, '/api/v2/instance?page=2', script_name: '/mastodon')
      _, empty = rack_request(:get, '/explore?page=&since_id=')

      expect(api.fetch('PATH_INFO')).to eq('/v2/instance')
      expect(rule_counts(api)).to eq('throttle_unauthenticated_api' => 1, 'throttle_unauthenticated_paging' => 1)
      expect(rule_counts(web)).to eq('throttle_unauthenticated_paging' => 2)
      expect(rule_counts(empty)).to be_empty
    end
  end

  it 'shares the confirmation IP bucket between web, setup, and API requests', :aggregate_failures do
    travel_to(boundary) do
      _, web = rack_request(:post, '/auth/confirmation')
      _, setup = rack_request(:put, '/auth/setup')
      _, api = rack_request(:post, '/api/v1/emails/confirmations', bearer: token)

      rule = 'throttle_email_confirmations/ip'
      expect(rule_counts(web).fetch(rule)).to eq(1)
      expect(rule_counts(setup).fetch(rule)).to eq(2)
      expect(rule_counts(api).fetch(rule)).to eq(3)
      expect(raw_counter(raw_counter_key(rule, remote_ip, 300))).to eq(3)
    end
  end

  it 'does not broaden exact API paths or special method matches', :aggregate_failures do
    [[:post, '/api/v1/accounts.json'], [:get, '/api/v1/accounts'], [:post, '/api/v1/apps.json'], [:get, '/api/v1/apps']].each do |method, path|
      _, env = rack_request(method, path)
      expect(rule_counts(env).keys).to eq(['throttle_unauthenticated_api'])
    end

    [[:post, '/api/v2/media.json'], [:get, '/api/v2/media'], [:post, '/api/v1/statuses/42/reblog'], [:delete, '/api/v1/statuses/abc']].each do |method, path|
      _, env = rack_request(method, path, bearer: token)
      expect(rule_counts(env).keys).to eq(%w(throttle_authenticated_api throttle_per_token_api))
    end
  end

  it 'checks the IP block before creating any counter and instruments and logs it once', :aggregate_failures do
    Fabricate(:ip_block, ip: '203.0.113.0/24', severity: :no_access)
    Rails.cache.delete(IpBlock::CACHE_KEY)
    allow(Rails.logger).to receive(:info).and_call_original

    reply = env = nil
    events = notifications do
      reply, env = rack_request(:get, '/api/v2/instance?max_id=42', 'action_dispatch.remote_ip' => '203.0.113.20')
    end

    expect(reply.status).to eq(403)
    expect(reply.headers['Content-Type']).to eq('text/plain')
    expect(reply.body).to eq("Forbidden\n")
    expect(env).to include('rack.attack.matched' => 'deny from blocklist', 'rack.attack.match_type' => :blocklist)
    expect(env).to_not have_key('rack.attack.throttle_data')
    expect(RedisConnection.with { |client| client.scan_each(match: "#{redis_namespace}:*").to_a }).to be_empty
    expect_rejection_events(events, :blocklist, env)
    expect(Rails.logger).to have_received(:info).with("Rate limit hit (blocklist): #{remote_ip} GET /api/v2/instance?max_id=42").once
  end

  it 'keeps the winning bucket and exact reset in controller headers and localizes and logs the rejection', :aggregate_failures do
    path = '/api/v2/instance?since_id=42'
    headers = { 'Authorization' => "Bearer #{token.token}", 'REMOTE_ADDR' => remote_ip }
    paging_key = raw_counter_key('throttle_authenticated_paging', owner_id, 900, at: boundary)
    RedisConnection.with { |client| client.set(paging_key, 299, ex: 900) }
    allow(Rails.logger).to receive(:info).and_call_original

    travel_to(boundary + 11) do
      expect(notifications { get path, headers: }).to be_empty
      expect(response).to have_http_status(200)
      expect_rate_headers(response.headers, limit: 300, remaining: 0, resets_at: boundary + 900)

      I18n.with_locale(:fr) do
        get(path, headers:)
        expect(response).to have_http_status(429)
        expect(response.parsed_body).to eq('error' => I18n.t('errors.429'))
        expect_rate_headers(response.headers, limit: 300, remaining: 0, resets_at: boundary + 900)
      end
    end

    expect(Rails.logger).to have_received(:info).with("Rate limit hit (throttle): #{remote_ip} GET #{path}").once
  end
end
