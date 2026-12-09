# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native account relationships API' do
  include_context 'with API authentication', oauth_scopes: 'read:follows'

  let(:path) { '/api/v1/accounts/relationships' }
  let(:viewer) { user.account }
  let(:blocked) { Fabricate(:remote_account, domain: 'blocked.example') }
  let(:allowed) { Fabricate(:remote_account, domain: 'allowed.example') }
  let(:suspended) { Fabricate(:account, suspended: true) }
  let(:deleted) { Fabricate(:account, requested_deletion: true) }
  let(:missing_id) { 9_000_000_000_000_000_000 }

  def read_relationships(params, native:, request_headers: headers, request_path: path)
    events = []
    queries = []
    observer = ->(*args) { events << args.last.slice(:endpoint, :path, :reason) }
    sql = ->(*args) { queries << args.last[:label] }
    ActiveSupport::Notifications.subscribed(observer, 'native.polled_read') do
      ActiveSupport::Notifications.subscribed(sql, 'sql.qsql') do
        get request_path, params:, headers: native ? request_headers.merge('X-Qsql-Native' => '1') : request_headers
      end
    end
    [[response.status, response.body, response.headers.values_at('Link', 'ETag', 'Cache-Control', 'Vary', 'WWW-Authenticate')],
     events, queries.grep(/\ANativePolledReadQueries::/).map { |query| query.delete_prefix('NativePolledReadQueries::') }]
  end

  def expect_candidate(result, route: :native, reason: :supported, status: 200)
    expect(result.first.first).to eq(status)
    expect(result[1]).to eq(route ? [{ endpoint: :relationships, path: route, reason: }] : [])
    JSON.parse(result.first[1])
  end

  def expect_parity(params, **)
    Rails.cache.clear
    candidate = read_relationships(params, native: true)
    body = expect_candidate(candidate, **)
    Rails.cache.clear
    stock, events, queries = read_relationships(params, native: false)
    expect(candidate.first).to eq(stock)
    expect(events).to be_empty
    expect(queries).to be_empty
    [body, candidate.last]
  end

  def expect_cache_arm(params, cold_response, *queries)
    result = read_relationships(params, native: true)
    expect([result.first, result.last]).to eq([cold_response, %w(RelationshipTargets[without_suspended]) + queries])
  end

  def relationship_key(id)
    ['relationships', viewer.id, id]
  end

  def domain_key(domain)
    ['exclude_domains', viewer.id, domain]
  end

  it 'retains every stock relationship field and the unsorted target order, including with_suspended' do
    viewer.follow!(blocked, reblogs: false, notify: false, languages: ['en'])
    blocked.follow!(viewer)
    FollowRequests.create!(account: viewer, target_account: blocked, show_reblogs: true, notify: true, languages: ['fr'])
    FollowRequests.create!(account: blocked, target_account: viewer)
    Block.create!(account: viewer, target_account: blocked)
    Block.create!(account: blocked, target_account: viewer)
    NativeMute.create!(account: viewer, target_account: blocked, hide_notifications: false, expires_at: 3.days.from_now)
    AccountPin.create!(account: viewer, target_account: blocked)
    AccountNote.create!(account: viewer, target_account: blocked, comment: 'Remember 🐘')
    AccountDomainBlock.create!(account: viewer, domain: blocked.domain)
    ids = [allowed.id, suspended.id, missing_id, deleted.id, viewer.id, blocked.id, allowed.id, blocked.id]

    body, queries = expect_parity({ id: ids, with_suspended: 'true' })

    expect(queries).to eq(%w(RelationshipTargets Relationships DomainBlocks))
    expect(body.pluck('id')).to match_array([blocked, allowed, viewer, suspended].map { |account| account.id.to_s })
    expect(body.find { |entry| entry.fetch('id') == blocked.id.to_s }).to include(
      'following' => true, 'showing_reblogs' => true, 'notifying' => true, 'languages' => ['en'],
      'followed_by' => true, 'blocking' => true, 'blocked_by' => true, 'muting' => true,
      'muting_notifications' => false, 'muting_expires_at' => NativeMute.lookup(viewer.id, blocked.id).expires_at.iso8601,
      'requested' => true, 'requested_by' => true, 'domain_blocking' => true, 'endorsed' => true, 'note' => 'Remember 🐘'
    )
    body, queries = expect_parity({ id: ids })
    expect(queries).to eq(%w(RelationshipTargets[without_suspended] Relationships DomainBlocks))
    expect(body.pluck('id')).to_not include(suspended.id.to_s)
  end

  it 'only reads real cache misses and preserves positive and negative entries across cache arms' do
    viewer.follow!(blocked)
    AccountDomainBlock.create!(account: viewer, domain: blocked.domain)
    params = { id: [allowed.id, blocked.id, missing_id, deleted.id, suspended.id, blocked.id] }
    keys = [relationship_key(allowed.id), relationship_key(blocked.id), domain_key(allowed.domain), domain_key(blocked.domain)]
    excluded_keys = [relationship_key(missing_id), relationship_key(deleted.id), relationship_key(suspended.id)]
    Rails.cache.clear

    cold = read_relationships(params, native: true)
    expect(cold.last).to eq(%w(RelationshipTargets[without_suspended] Relationships DomainBlocks))
    cold_cache = Rails.cache.read_multi(*keys, *excluded_keys)
    expect(cold_cache).to include(domain_key(allowed.domain) => nil, domain_key(blocked.domain) => true)
    expect(cold_cache.keys).to match_array(keys)

    expect_cache_arm(params, cold.first)
    Rails.cache.delete(relationship_key(blocked.id))
    expect_cache_arm(params, cold.first, 'Relationships')
    Rails.cache.delete(domain_key(allowed.domain))
    expect_cache_arm(params, cold.first, 'DomainBlocks')
    expect(Rails.cache.read_multi(*keys)).to eq(cold_cache)

    Rails.cache.clear
    expect(read_relationships(params, native: false).first).to eq(cold.first)
    expect(Rails.cache.read_multi(*keys, *excluded_keys)).to eq(cold_cache)
  end

  it 'keeps stock parameter coercions on unsupported requests and stops before dispatch on failed auth' do
    expect(expect_parity({}).first).to eq([])
    expect_parity({ id: blocked.id, with_suspended: '0' })
    expect_parity({ id: blocked.id, limit: 3 }, route: :fallback, reason: :unsupported_params)
    expect_parity({ id: "#{blocked.id}sentinel" }, route: :fallback, reason: :unsupported_account_id)
    expect_parity({ id: [2**63] }, route: :fallback, reason: :unsupported_account_id)
    expect_parity({ id: [blocked.id, suspended.id], with_suspended: ['true'] }, route: :fallback, reason: :unsupported_with_suspended)
    unauthenticated = read_relationships({ id: blocked.id }, native: true, request_headers: {})
    expect_candidate(unauthenticated, route: nil, status: 401)
    expect(unauthenticated.last).to be_empty
  end

  it 'matches complete responses for seeded requests over a mixed-size cacheable relationship graph' do
    random = Random.new(378_010)
    targets = Array.new(40) { Fabricate(:remote_account, domain: %w(one.example two.example three.example).sample(random:)) }.shuffle(random:)
    AccountDomainBlock.create!(account: viewer, domain: 'one.example')
    targets.each do |target|
      viewer.follow!(target, reblogs: random.rand(2).zero?, notify: random.rand(2).zero?) if random.rand(3).zero?
      target.follow!(viewer) if random.rand(3).zero?
      NativeMute.create!(account: viewer, target_account: target, hide_notifications: random.rand(2).zero?) if random.rand(5).zero?
      Block.create!(account: target, target_account: viewer) if random.rand(5).zero?
    end
    targets.first(4).each { |target| target.update_columns(suspended_at: Time.current) }
    targets.last(4).each { |target| target.update_columns(requested_deletion_at: Time.current) }
    ids = targets.map(&:id) + [missing_id, viewer.id]

    30.times do
      sample = ids.sample(random.rand(1..ids.size), random:)
      sample += sample.sample(2, random:) if random.rand(2).zero?
      expect_parity({ id: sample.one? && random.rand(2).zero? ? sample.first : sample, with_suspended: %w(true false 0).sample(random:) })
    end
  end

  describe 'default browser batch' do
    let(:ids) { [allowed.id, suspended.id, missing_id, deleted.id, viewer.id, blocked.id, allowed.id] }
    let(:query) { browser_query(ids) }

    def browser_query(target_ids, key: 'id[]', flag_last: false)
      id_params = target_ids.map { |id| "#{key}=#{id}" }.join('&')
      flag_last ? "#{id_params}&with_suspended=true" : "with_suspended=true&#{id_params}"
    end

    def read_browser_batch(request_query = query, request_headers: headers, stock: false, opt_in: false)
      @stock_browser_batch = stock
      read_relationships(nil, native: opt_in, request_headers:, request_path: "#{path}?#{request_query}")
    end

    def auth_queries(&block)
      capture_notifications('sql.qsql', &block).map { |event| event.payload[:label] }.grep(/\ANativeApiAuthQueries::/)
    end

    def expect_independent_auth_reads(&block)
      events = capture_notifications(/\Asql\.(active_record|qsql)\z/, &block)
      expect(events.filter_map { |event| event.payload[:label] if event.name == 'sql.qsql' })
        .to eq(%w(NativeApiAuthQueries::Discriminator NativeApiAuthQueries::Lookup))
      expect(events.filter_map { |event| event.payload[:sql] if event.name == 'sql.active_record' })
        .not_to include(a_string_matching(/\bSELECT\b.*\bFROM\s+"?(?:oauth_access_tokens|users)\b/im))
    end

    def revoke_in_per_token_throttle
      bucket = "throttle_per_token_api:#{token.id}"
      allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
        count.call(key, period).tap do
          token.update_column(:revoked_at, Time.current) if key == bucket && token.revoked_at.nil?
        end
      end
    end

    before do
      allow(NativeApiAuth).to receive(:account_relationships_request?).and_wrap_original do |predicate, request|
        !@stock_browser_batch && predicate.call(request)
      end
      user.update!(current_sign_in_at: Time.current)
      token.update!(last_used_at: Time.current)
    end

    it 'keeps the default on stock in a Rails transaction without changing the render opt-in', :aggregate_failures do
      ApplicationRecord.transaction(requires_new: true) do
        expect(ApplicationRecord.connection_pool.active_connection&.transaction_open?).to be(true)
        stock = read_browser_batch(stock: true)
        expect(auth_queries { expect(read_browser_batch).to eq(stock) }).to be_empty
        opt_in = read_browser_batch(opt_in: true)
        expect_candidate(opt_in)
        expect(opt_in.first).to eq(stock.first)
        expect(opt_in.last).to include('RelationshipTargets')
      end
    end

    context 'with committed accounts', :clean_committed_records, use_transactional_tests: false do
      it 'matches complete cold and warm stock responses and cache entries, including after invalidation', :aggregate_failures do
        viewer.follow!(blocked, reblogs: false, notify: true, languages: %w(en fr))
        AccountDomainBlock.create!(account: viewer, domain: blocked.domain)
        query
        Rails.cache.clear
        stock = read_browser_batch(stock: true)
        keys = ids.uniq.map { |id| relationship_key(id) } + [domain_key(allowed.domain), domain_key(blocked.domain)]
        stock_cache = Rails.cache.read_multi(*keys)
        Rails.cache.clear

        cold = nil
        sql = capture_notifications(/\Asql\.(active_record|qsql)\z/) { cold = read_browser_batch }
        expect_candidate(cold)
        expect(cold.first).to eq(stock.first)
        expect(cold.last).to eq(%w(RelationshipTargets Relationships DomainBlocks))
        expect(sql.map { |event| event.payload[:label] }).to include('NativeApiAuthQueries::Discriminator', 'NativeApiAuthQueries::Lookup')
        ar_queries = sql.filter_map { |event| event.payload[:sql] if event.name == 'sql.active_record' }
        expect(ar_queries).not_to include(a_string_matching(/\b(?:FROM|JOIN)\s+"?(?:accounts|users|follows|oauth_access_tokens)\b/i))
        expect(Rails.cache.read_multi(*keys)).to eq(stock_cache)

        warm = read_browser_batch
        expect(warm.first).to eq(cold.first)
        expect(warm.last).to eq(['RelationshipTargets'])

        viewer.unfollow!(blocked)
        refreshed = read_browser_batch
        expect(expect_candidate(refreshed)).to include(a_hash_including('id' => blocked.id.to_s, 'following' => false, 'domain_blocking' => true))
        expect(refreshed.last).to eq(%w(RelationshipTargets Relationships))
        expect(refreshed.first).to eq(read_browser_batch(stock: true).first)
      end

      it 'supports a 39-ID encoded batch with the flag last and a signed bigint boundary ID', :aggregate_failures do
        encoded_query = browser_query(ids + [2**63 - 1] * 32, key: 'id%5b%5d', flag_last: true)
        result = read_browser_batch(encoded_query)
        expect_candidate(result)
        expect(result.first).to eq(read_browser_batch(encoded_query, stock: true).first)
      end

      it 'uses stock auth and rendering for alternative parameters and cookie requests' do
        [browser_query(ids.take(6)), browser_query(ids * 6), query.sub('true', '1'), "#{query}&with_suspended=true",
         query.sub("id[]=#{ids.first}", "id[]=0#{ids.first}"), query.sub("id[]=#{missing_id}", "id[]=#{2**63}"),
         "#{query}&format=json", "#{query}&access_token=#{token.token}"].each do |fallback_query|
          stock = read_browser_batch(fallback_query, stock: true)
          expect(auth_queries { expect(read_browser_batch(fallback_query)).to eq(stock) }).to be_empty
        end

        request_headers = headers.merge('Cookie' => 'relationship-probe=present')
        stock = read_browser_batch(request_headers:, stock: true)
        expect(auth_queries { expect(read_browser_batch(request_headers:)).to eq(stock) }).to be_empty
      end

      it 'keeps prevented-write contexts on stock', :aggregate_failures do
        stock = read_browser_batch(stock: true)
        expect_candidate(stock, route: nil)

        # With only a primary, ApplicationRecord inherits the Base connection;
        # a role block scoped to ApplicationRecord would not prevent writes.
        ActiveRecord::Base.connected_to(role: :writing, prevent_writes: true) do
          expect(Account.current_preventing_writes).to be(true)
          expect(Doorkeeper::AccessToken.current_preventing_writes).to be(true)
          expect(auth_queries { expect(read_browser_batch).to eq(stock) }).to be_empty
        end
      end

      it 'keeps replica configurations on stock in both Rack and the controller', :aggregate_failures do
        stock = read_browser_batch(stock: true)
        expect_candidate(stock, route: nil)

        # Exercise the module predicate in Rack and its instance copy in the
        # controller without switching the test database's boot-time roles.
        ClimateControl.modify REPLICA_DB_NAME: 'relationship-replica-probe' do
          expect(auth_queries { expect(read_browser_batch).to eq(stock) }).to be_empty
          opted_in = read_browser_batch(opt_in: true)
          expect_candidate(opted_in, route: :fallback, reason: :read_replica)
          expect(opted_in.first).to eq(stock.first)
          expect(opted_in.last).to be_empty
        end
      end

      it 'uses stock auth and rendering for an unsupported token configuration', :aggregate_failures do
        allow(Doorkeeper.configuration).to receive(:token_secret_fallback_strategy).and_return(Doorkeeper::SecretStoring::Plain)
        stock = read_browser_batch(stock: true)
        expect_candidate(stock, route: nil)
        expect(auth_queries { expect(read_browser_batch).to eq(stock) }).to be_empty
      end

      it 'rechecks revocation independently from the Rack throttle classification', :aggregate_failures do
        browser_batch = query # Fabricate accounts before observing request SQL.
        revoke_in_per_token_throttle

        expect_independent_auth_reads { expect_candidate(read_browser_batch(browser_batch), route: nil, status: 401) }
      end

      it 'uses only the independent throttle and controller reads for an ownerless browser batch', :aggregate_failures do
        token.update!(resource_owner_id: nil)
        encoded_query = browser_query(1901..1907, key: 'id%5B%5D', flag_last: true)
        stock = read_browser_batch(encoded_query, stock: true)
        expect_candidate(stock, route: nil, status: 422)
        expect_independent_auth_reads { expect(read_browser_batch(encoded_query)).to eq(stock) }

        revoke_in_per_token_throttle
        revoked = nil
        expect_independent_auth_reads { revoked = read_browser_batch(encoded_query) }
        expect_candidate(revoked, route: nil, status: 401)
        expect(revoked).to eq(read_browser_batch(encoded_query, stock: true))
      end
    end
  end
end
