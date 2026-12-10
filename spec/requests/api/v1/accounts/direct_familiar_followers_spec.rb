# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Direct scalar familiar followers API' do
  include_context 'with API authentication', oauth_scopes: 'read:follows'

  let(:path) { '/api/v1/accounts/familiar_followers' }
  let(:target) { Fabricate(:account, id: 117_733_890_259_194_309) }
  let(:query) { "id=#{target.id}" }

  def read_followers(request_query = query, direct: true, request_headers: headers)
    # Materialize fixtures and any Rack header values before observing the request.
    allow(NativeFamiliarFollowers).to receive(:scalar_request?).and_wrap_original { |predicate, request| direct && predicate.call(request) }
    ActiveRecord::Base.connection_handler.clear_active_connections! unless ApplicationRecord.connection_pool.active_connection&.transaction_open?
    events = capture_notifications(/\A(?:sql\.(?:active_record|qsql(?:\.entity_cache|\.setting)?)|native\.web_client_read)\z/) do
      get "#{path}?#{request_query}", headers: request_headers
    end
    payloads = events.select { |event| event.name == 'native.web_client_read' }.map { |event| event.payload.slice(:endpoint, :path, :reason) }
    labels = events.filter_map { |event| event.payload[:label] if event.name.start_with?('sql.qsql') }
    ar_sql = events.filter_map { |event| event.payload[:sql] if event.name == 'sql.active_record' }
    snapshot = [response.status, response.body, response.headers.values_at('Content-Type', 'Link', 'ETag', 'Cache-Control', 'Vary', 'WWW-Authenticate')]
    [snapshot, payloads, labels, ar_sql]
  end

  def expect_parity(request_query = query, route: :native, reason: :supported, status: 200, request_headers: headers)
    yield if block_given?
    stock, stock_events = read_followers(request_query, direct: false, request_headers:)
    yield if block_given?
    candidate, events, labels, ar_sql = read_followers(request_query, request_headers:)

    expect(stock_events).to be_empty
    expect(candidate.first).to eq(status)
    expect(candidate).to eq(stock)
    expect(events).to eq(route ? [{ endpoint: :familiar_followers, path: route, reason: }] : [])
    [JSON.parse(candidate[1]), labels, ar_sql]
  end

  it 'keeps both auth and data on stock with a Rails-owned transaction' do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    ApplicationRecord.transaction(requires_new: true) do
      _body, labels = expect_parity(route: nil)
      expect(labels.grep(/NativeApiAuthQueries|NativeFamiliarFollowerQueries/)).to be_empty
    end
  end

  context 'with committed fixtures', :clean_committed_records, use_transactional_tests: false do
    before do
      # Instance membership is unrelated to the response. A concurrent refresh
      # leaves a temporary schema on the shared PostgreSQL test session.
      allow(Instance).to receive(:refresh)
      user.update!(current_sign_in_at: Time.current)
      token.update!(last_used_at: Time.current)
      allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    end

    def overlap(follower, account = target)
      user.account.follow!(follower)
      follower.follow!(account)
    end

    it 'keeps the complete nested payload, intersection, and stock follow order', :aggregate_failures do
      role = Fabricate(:user_role, highlighted: true)
      local_user = Fabricate(:user, role:, settings_attributes: { 'noindex' => true })
      local = local_user.account
      local.update!(locked: true, discoverable: true, note: 'Hello <world>')
      remote = Fabricate(:remote_account, hide_collections: nil)
      outsider = Fabricate(:account)
      hidden = Fabricate(:account, hide_collections: true)
      [local, remote, hidden].each { |follower| user.account.follow!(follower) }
      [remote, outsider, hidden, local].each { |follower| follower.follow!(target) }
      NativeMute.create!(account: user.account, target_account: local)
      Block.create!(account: remote, target_account: user.account)

      body, labels, ar_sql = expect_parity

      expect(body.sole.fetch('id')).to eq(target.id.to_s)
      profiles = body.sole.fetch('accounts').index_by { |profile| profile.fetch('id') }
      expect(profiles.keys).to contain_exactly(local.id.to_s, remote.id.to_s)
      expect(profiles.fetch(local.id.to_s)).to include('noindex' => true, 'roles' => [include('id' => role.id.to_s)])
      expect(profiles.fetch(local.id.to_s).fetch('feature_approval')).to include('current_user' => 'automatic')
      expect(labels.grep(/NativeApiAuthQueries::/)).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner))
      expect(labels).to include('NativeFamiliarFollowerQueries::Target', 'NativeFamiliarFollowerQueries::TargetFollows', 'HomeStatusPageQueries::Authors')
      expect(ar_sql).not_to include(a_string_matching(/\b(?:FROM|JOIN)\s+"?(?:accounts|account_stats|users|user_roles|follows|oauth_access_tokens)\b/i))
    end

    it 'uses the stock serializer with cold emoji, noindex and Everyone reads', :aggregate_failures do
      emoji = Fabricate(:custom_emoji)
      follower = Fabricate(:account, note: "Hello :#{emoji.shortcode}:")
      overlap(follower)
      Setting['noindex'] = true
      UserRole.everyone

      body, labels = expect_parity do
        Rails.cache.delete(EntityCache.instance.to_key(:emoji, emoji.shortcode, nil))
        Rails.cache.delete(Setting.cache_key('noindex'))
      end

      expect(body.sole.fetch('accounts').sole).to include('noindex' => true, 'emojis' => [include('shortcode' => emoji.shortcode)])
      expect(labels).to include('NativeApiAuthQueries::FindEveryone', 'SettingQueries::ByKey', 'EntityCacheQueries::Emojis[local]')
    end

    it 'distinguishes missing targets, hidden collections and unavailable follower profiles', :aggregate_failures do
      hidden = Fabricate(:account, hide_collections: true)
      suspended = Fabricate(:account, suspended: true)
      deleted = Fabricate(:account, requested_deletion: true)
      unavailable = Fabricate(:remote_account, note: 'not visible')
      overlap(unavailable)
      overlap(Fabricate(:account), hidden)
      unavailable.update_columns(suspended_at: Time.current)

      body, = expect_parity
      expect(body.sole.fetch('accounts')).to contain_exactly(include('id' => unavailable.id.to_s, 'suspended' => true, 'note' => ''))
      hidden_body, hidden_labels = expect_parity("id=#{hidden.id}")
      expect(hidden_body).to eq([{ 'id' => hidden.id.to_s, 'accounts' => [] }])
      expect(hidden_labels).not_to include('HomeStatusPageQueries::Authors')
      [suspended.id, deleted.id, (2**63) - 1].each { |id| expect(expect_parity("id=#{id}").first).to eq([]) }
    end

    it 'falls back for noncanonical queries, cookie and non-Bearer auth, and prevented writes', :aggregate_failures do
      ['', "id%5B%5D=#{target.id}", "#{query}&#{query}", "id=0#{target.id}", "id=#{2**63}", "#{query}&limit=2", "#{query}&format=json"].each do |alternative|
        _body, labels = expect_parity(alternative, route: nil)
        expect(labels.grep(/NativeApiAuthQueries|NativeFamiliarFollowerQueries/)).to be_empty
      end
      _body, labels = expect_parity(route: nil, request_headers: headers.merge('Cookie' => 'probe=present'))
      expect(labels.grep(/NativeApiAuthQueries|NativeFamiliarFollowerQueries/)).to be_empty
      # Some Rack/request integrations reject a colliding header+query
      # credential before the action. Compare against the exact stock outcome.
      [headers, {}].each do |request_headers|
        matched_query = "#{query}&access_token=#{token.token}"
        stock, = read_followers(matched_query, direct: false, request_headers:)
        expect(stock.first).to be_in([200, 401])
        route = nil
        _body, labels = expect_parity(matched_query, route:, reason: :unsupported_request, status: stock.first, request_headers:)
        expect(labels.grep(/NativeApiAuthQueries|NativeFamiliarFollowerQueries/)).to be_empty
      end

      ActiveRecord::Base.connected_to(role: :writing, prevent_writes: true) do
        _body, labels = expect_parity(route: nil)
        expect(labels.grep(/NativeApiAuthQueries|NativeFamiliarFollowerQueries/)).to be_empty
      end
    end

    it 'falls back to the stock renderer for nested moves and local mention lookups' do
      follower = Fabricate(:account, moved_to_account: Fabricate(:account))
      overlap(follower)
      body, = expect_parity(route: :fallback, reason: :unsupported_profile)
      expect(body.sole.fetch('accounts').sole.fetch('moved')).not_to be_nil

      follower.update_columns(moved_to_account_id: nil, note: "Hello @#{user.account.username}")
      body, = expect_parity(route: :fallback, reason: :unsupported_profile)
      expect(body.sole.fetch('accounts').sole.fetch('note')).to include('class="u-url mention"')
    end

    it 'falls back on a recoverable graph read failure' do
      overlap(Fabricate(:account))
      allow(NativeFamiliarFollowerQueries::TargetFollows).to receive(:call).and_raise(PG::QueryCanceled)

      expect_parity(route: :fallback, reason: :unavailable_read)
    end

    it 'keeps negative auth outside graph dispatch', :aggregate_failures do
      expect(expect_parity(route: nil, status: 401, request_headers: {}).second.grep(/NativeApiAuthQueries/)).to be_empty
      expect(expect_parity(route: nil, status: 401, request_headers: { 'Authorization' => 'Bearer no-such-token' }).second.grep(/NativeApiAuthQueries/))
        .to eq(%w(NativeApiAuthQueries::RequestToken))
      token.update!(scopes: 'read:accounts')
      expect_parity(route: nil, status: 403)
      token.update!(scopes: 'read:follows', created_at: 1.hour.ago, expires_in: 60)
      expect_parity(route: nil, status: 401)
      token.update!(expires_in: nil, resource_owner_id: nil)
      _body, labels = expect_parity(route: nil, status: 422)
      expect(labels).to eq(%w(NativeApiAuthQueries::RequestToken))
    end

    it 'rejects revocation after Rack has classified the bearer' do
      bucket = "throttle_per_token_api:#{token.id}"
      allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
        count.call(key, period).tap do
          if key == bucket && token.revoked_at.nil?
            Doorkeeper::AccessToken.connection_pool.with_connection(prevent_permanent_checkout: true) do
              token.update_column(:revoked_at, Time.current)
            end
          end
        end
      end

      candidate, events, labels = read_followers
      expect(candidate.first).to eq(401)
      expect(events).to be_empty
      expect(labels).to eq(%w(NativeApiAuthQueries::RequestToken))
      expect(candidate).to eq(read_followers(direct: false).first)
    end
  end
end
