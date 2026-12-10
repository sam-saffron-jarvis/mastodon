# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Canonical browser suggestions', :clean_committed_records, use_transactional_tests: false do
  let(:path) { '/api/v2/suggestions?limit=20' }
  let(:user) { Fabricate(:user, current_sign_in_at: Time.current) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:accounts', last_used_at: Time.current) }
  let(:ownerless) { Fabricate(:accessible_access_token, resource_owner_id: nil, scopes: 'read:accounts', last_used_at: Time.current) }
  let(:recommendations_key) { "follow_recommendations/#{user.account_id}" }
  let(:token_read) { 'NativeApiAuthQueries::RequestToken' }
  let(:profile_read) { 'NativeTimelineAccountQueries::SuggestionProfiles' }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
    Rails.cache.write(recommendations_key, [], expires_in: 15.minutes)
  end

  it 'keeps the genuine warm empty page at zero AR SQL, instantiation events, and primary checkouts', :aggregate_failures do
    stock = read_suggestions(candidate: false)
    expect(stock.first(2)).to eq([200, '[]'])
    pool = ApplicationRecord.connection_pool
    allow(pool).to receive(:checkout).and_call_original
    expect(NativeSuggestionPage).not_to receive(:render)

    expect(read_suggestions).to eq(stock)
    expect(@events.map(&:name).uniq).to eq(['sql.qsql'])
    expect(pool).not_to have_received(:checkout)
    expect(token_selects).to eq([:typed])
    expect(query_labels).to eq([token_read, *%w(Owner OwnerAccount OwnerWebauthn OwnerRole).map { |query| "NativeSuggestionsAuthQueries::#{query}" }])
    expect(Rails.cache.read(recommendations_key)).to eq([])
  end

  it 'bootstraps a missing Everyone role only at the stock role boundary', :aggregate_failures do
    stock, native = paired do |candidate|
      UserRole.where(id: UserRole::EVERYONE_ROLE_ID).delete_all
      result = read_suggestions(candidate:)
      expect(result.first).to eq(200)
      expect(UserRole.find(UserRole::EVERYONE_ROLE_ID)).to have_attributes(
        permissions: UserRole::Flags::DEFAULT, position: UserRole::NOBODY_POSITION
      )
      if candidate
        expect(@events.map(&:name).grep(/active_record/)).to be_empty
        expect(query_labels).to include('NativeApiAuthQueries::InsertEveryone')
      end
      result
    end
    expect(native).to eq(stock)
  end

  it 'fills the cold cache with stock sources and shuffling, then renders ordinary local rows through one Home projection', :aggregate_failures do
    previous_featured = Setting.bootstrap_timeline_accounts
    previous_noindex = Setting.noindex
    role = Fabricate(:user_role, highlighted: true, color: '#335577')
    first = Fabricate(:user, role:, account_attributes: { note: 'See https://example.org', fields: [{ name: 'Work', value: 'https://example.org' }] }).account
    second = Fabricate(:user).account
    blocked = Fabricate(:user).account
    friend = Fabricate(:user, account_attributes: { hide_collections: false }).account
    user.account.follow!(friend)
    friend.follow!(first)
    user.account.block!(blocked)
    AccountSummary.create!(account_id: second.id, language: 'en')
    FollowRecommendation.create!(account_id: second.id, rank: 1, reason: %w(most_followed most_interactions))
    Setting.bootstrap_timeline_accounts = [first.acct, blocked.acct].join(',')
    Setting.noindex = true
    first.account_stat.update!(followers_count: 23)

    expect(NativeSuggestions).not_to receive(:load)
    stock, native = paired do |candidate|
      result = with_cold_recommendations { read_suggestions(candidate:) }
      expect(result.first).to eq(200)
      cache = Rails.cache.read(recommendations_key)
      expect(cache.to_h).to eq(first.id => %i(featured friends_of_friends), second.id => %i(most_followed most_interactions))
      expect(response.parsed_body.pluck(:account).pluck(:id)).to eq(cache.map { |id, _sources| id.to_s })
      expect(response.parsed_body).to include(include(source: 'staff', sources: %w(featured friends_of_friends), account: include(id: first.id.to_s, followers_count: 23, noindex: true, roles: [include(id: role.id.to_s)])))
      expect(query_labels.count(profile_read)).to eq(candidate ? 1 : 0)
      ar_sql = @events.filter_map { |event| event.payload[:sql] if event.name == 'sql.active_record' }
      expect(ar_sql.grep(/\AWITH first_degree AS \(/).size).to eq(candidate ? 0 : 1)
      if candidate
        expect(@events.map(&:name).grep(/active_record/)).to be_empty
        expect(query_labels.grep(/\ANativeSuggestionQueries::/)).to eq(%w(ExcludedIds ExcludedDomains Featured FriendsOfFriends RecentFollows Global).map { |query| "NativeSuggestionQueries::#{query}" })
      end
      [result, cache]
    end

    expect(native).to eq(stock)
    expect(read_suggestions).to eq(native.first)
    expect(query_labels.count(profile_read)).to eq(1)
    expect(@events.map(&:name).uniq).to eq(['sql.qsql'])

    user.account.follow!(first)
    expect(Rails.cache.read(recommendations_key)).to be_nil
    expect(read_suggestions.first).to eq(200)
    expect(response.parsed_body.pluck(:account).pluck(:id)).to eq([second.id.to_s])
    expect(query_labels.count(profile_read)).to eq(1)
  ensure
    Setting.bootstrap_timeline_accounts = previous_featured if defined?(previous_featured)
    Setting.noindex = previous_noindex if defined?(previous_noindex)
  end

  it 'does not seed the shared shuffle from a different order for multiple featured profiles' do
    previous_featured = Setting.bootstrap_timeline_accounts
    featured = Fabricate.times(2, :user).map(&:account)
    Setting.bootstrap_timeline_accounts = featured.map(&:acct).join(',')

    stock, native = paired do |candidate|
      result = with_cold_recommendations { read_suggestions(candidate:) }
      expect(result.first).to eq(200)
      expect(response.parsed_body.pluck(:account).pluck(:id)).to match_array(featured.map { |account| account.id.to_s })
      expect(query_labels).not_to include('NativeSuggestionQueries::FriendsOfFriends')
      [result, Rails.cache.read(recommendations_key)]
    end

    expect(native).to eq(stock)
  ensure
    Setting.bootstrap_timeline_accounts = previous_featured
  end

  it 'keeps mixed, locked, mention-bearing, and missing rows on the stock projection without refetching the page' do
    ordinary = Fabricate(:user).account
    complex = [Fabricate(:remote_account), Fabricate(:account, locked: true), Fabricate(:account, note: "See @#{ordinary.username}")]
    missing_id = 42

    complex.map(&:id).push(missing_id).each do |complex_id|
      page = [[ordinary.id, [:featured]], [complex_id, [:most_followed]]]
      replacement = [[ordinary.id, [:friends_of_friends]]]

      stock, native = paired do |candidate|
        Rails.cache.write(recommendations_key, page, expires_in: 15.minutes)
        result = offer_current_page_then_replace_cache(replacement) { read_suggestions(candidate:) }

        expect(result.first).to eq(200)
        expect(response.parsed_body.pluck(:account).pluck(:id)).to eq(page.map(&:first).reject { |id| id == missing_id }.map(&:to_s))
        expect(response.parsed_body.first[:sources]).to eq(['featured'])
        expect(Rails.cache.read(recommendations_key)).to eq(replacement)
        expect(query_labels.count(profile_read)).to eq(candidate ? 1 : 0)
        result
      end

      expect(native).to eq(stock)
    end
  end

  it 'keeps the ordinary profile on Rails if its hydration was already cached before recommendation selection', :aggregate_failures do
    suggested = Fabricate(:account, display_name: 'Already cached')
    Rails.cache.write(recommendations_key, [[suggested.id, [:featured]]], expires_in: 15.minutes)

    stock, native = paired do |candidate|
      suggested.update_column(:display_name, 'Already cached')
      after_throttle do
        Account.where(id: [suggested.id]).includes(:account_stat, :user).load
        commit_independently { Account.where(id: suggested.id).update_all(display_name: 'Separately committed') }
      end

      result = read_suggestions(candidate:)
      expect(result.first).to eq(200)
      expect(response.parsed_body.first.dig(:account, :display_name)).to eq('Already cached')
      expect(query_labels).not_to include(profile_read)
      result
    end

    expect(native).to eq(stock)
  end

  it 'leaves scoped related models and replica configuration on stock hydration', :aggregate_failures do
    suggested = Fabricate(:user).account
    Rails.cache.write(recommendations_key, [[suggested.id, [:featured]]], expires_in: 15.minutes)

    AccountStat.where(account_id: suggested.id).scoping do
      result = read_suggestions
      expect(query_labels).not_to include(profile_read)
      expect(result).to eq(read_suggestions(candidate: false))
    end

    allow(DatabaseHelper).to receive(:replica_enabled?).and_return('replica')
    result = read_suggestions
    expect(query_labels).not_to include(profile_read)
    expect(result).to eq(read_suggestions(candidate: false))
  end

  it 'does not add a physical token read on a cached miss or a valid ownerless rejection', :aggregate_failures do
    ClimateControl.modify DISALLOW_UNAUTHENTICATED_API_ACCESS: nil do
      { ownerless.token => 422, 'missing-suggestions-bearer' => 401 }.each do |credential, status|
        stock = read_suggestions(candidate: false, credential:)
        expect(stock.first).to eq(status)
        expect(token_selects).to eq(%i(database cached))

        expect(read_suggestions(credential:)).to eq(stock)
        expect(token_selects).to eq([:typed])
        expect(query_labels).to eq([token_read])
      end
    end
  end

  it 'keeps a live token cache entry across independent revocation and unrelated cached reads', :aggregate_failures do
    stock, native = paired do |candidate|
      token.update_columns(revoked_at: nil)
      after_throttle do
        Account.where(id: user.account_id).load
        commit_independently { Doorkeeper::AccessToken.where(id: token.id).update_all(revoked_at: Time.current) }
      end

      first = read_suggestions(candidate:)
      expect(first.first).to eq(200)
      expect(token_selects).to eq(candidate ? [:typed] : %i(database cached))
      later = read_suggestions(candidate:)
      expect(later.first).to eq(401)
      [first, later]
    end

    expect(native).to eq(stock)
  end

  it 'observes revocation in the same request when a write invalidates the token cache', :aggregate_failures do
    stock, native = paired do |candidate|
      token.update_columns(revoked_at: nil)
      after_throttle { Doorkeeper::AccessToken.where(id: token.id).update_all(revoked_at: Time.current) }

      result = read_suggestions(candidate:)
      expect(result.first).to eq(401)
      expect(token_selects).to eq(candidate ? %i(typed database) : %i(database database))
      result
    end

    expect(native).to eq(stock)
  end

  it 'extracts the controller credential independently rather than taking it from the throttle snapshot', :aggregate_failures do
    replacement = ownerless.token
    allow(MastodonRequestThrottle::Request).to receive(:new).and_wrap_original do |build, *args|
      build.call(*args).tap { |request| @throttle_request = request }
    end

    ClimateControl.modify DISALLOW_UNAUTHENTICATED_API_ACCESS: nil do
      stock, native = paired do |candidate|
        after_throttle { @throttle_request.set_header('HTTP_AUTHORIZATION', "Bearer #{replacement}") }

        result = read_suggestions(candidate:)
        expect(result.first).to eq(422)
        expect(token_selects).to eq(candidate ? %i(typed database) : %i(database database))
        result
      end

      expect(native).to eq(stock)
    end
  end

  it 'checks the current account after the owner was read, not at the throttle or User lookup', :aggregate_failures do
    stock, native = paired do |candidate|
      Account.where(id: user.account_id).update_all(suspended_at: nil)
      token.update_columns(last_used_at: nil)
      # The locale and sign-in callbacks already obtained the User. The fresh
      # account check is later than this tracking write in the stock pipeline.
      observer = lambda do |event|
        next unless event.payload[:label] == 'NativeApiAuthQueries::TrackLastUse' || event.payload[:sql].to_s.match?(/\AUPDATE "oauth_access_tokens"/)

        commit_independently { Account.where(id: user.account_id).update_all(suspended_at: Time.current) }
      end

      result = ActiveSupport::Notifications.subscribed(observer, /\Asql\.(?:active_record|qsql)\z/) { read_suggestions(candidate:) }
      expect(result.first).to eq(403)
      expect(token.reload.last_used_at).to be_present
      result
    end

    expect(native).to eq(stock)
  end

  it 'evaluates the role after the WebAuthn check in both arms', :aggregate_failures do
    role = Fabricate(:user_role)
    user.update_columns(role_id: role.id, otp_required_for_login: false)

    stock, native = paired do |candidate|
      role.update_columns(require_2fa: false)
      observer = lambda do |event|
        next unless event.payload[:label] == 'NativeSuggestionsAuthQueries::OwnerWebauthn' || event.payload[:sql].to_s.match?(/\bFROM "webauthn_credentials"/)

        commit_independently { UserRole.where(id: role.id).update_all(require_2fa: true) }
      end

      result = ActiveSupport::Notifications.subscribed(observer, /\Asql\.(?:active_record|qsql(?:\.(?:setting|entity_cache))?)\z/) { read_suggestions(candidate:) }
      expect(result.first).to eq(403)
      result
    end

    expect(native).to eq(stock)
  end

  it 'keeps cache selection and rendering lazy in both the ordinary and optional renderer' do
    suggested = Fabricate(:remote_account, note: '<p>Keep the visible row</p>')
    ordered = [[suggested.id, %i(most_followed friends_of_friends)], [-100, [:featured]]]

    [nil, '1'].each do |render_hint|
      stock, native = paired do |candidate|
        Rails.cache.write(recommendations_key, [], expires_in: 15.minutes)
        after_throttle { Rails.cache.write(recommendations_key, ordered, expires_in: 15.minutes) }

        result = read_suggestions(candidate:, extra_headers: { 'X-Qsql-Native' => render_hint })
        expect(response.parsed_body).to contain_exactly(include(account: include(id: suggested.id.to_s), sources: %w(most_followed friends_of_friends)))
        expect(Rails.cache.read(recommendations_key)).to eq(ordered)
        result
      end

      expect(native).to eq(stock)
    end
  end

  it 'does not fetch recommendations on scope denial and keeps stock last-use tracking', :aggregate_failures do
    allow(Rails.cache).to receive(:fetch).and_call_original
    expect(Rails.cache).not_to receive(:fetch).with(recommendations_key, any_args)

    freeze_time do
      stock, native = paired do |candidate|
        token.update_columns(last_used_at: nil, last_used_ip: nil, scopes: 'write:accounts')
        result = read_suggestions(candidate:, extra_headers: { 'REMOTE_ADDR' => '192.0.2.10' })
        expect(result.first).to eq(403)
        expect(token.reload).to have_attributes(last_used_at: Time.current, last_used_ip: IPAddr.new('192.0.2.10'))
        result
      end

      expect(native).to eq(stock)
    end
  end

  it 'does not admit nearby request shapes' do
    requests = [
      { url: '/api/v2/suggestions' },
      { url: '/api/v2/suggestions/?limit=20' },
      { url: '/api/v2//suggestions?limit=20' },
      { url: '/api/v2/suggestions?limit=%32%30' },
      { url: "#{path}&offset=0" },
      { url: "#{path}&limit=20" },
      { url: "#{path}&access_token=#{token.token}", credential: nil },
      { method: :head },
      { credential: nil },
      { credential: nil, extra_headers: { 'X_HTTP_AUTHORIZATION' => "Bearer #{token.token}" } },
      { extra_headers: { 'Cookie' => 'unrelated=1' } },
      { extra_headers: { 'X-HTTP-Method-Override' => 'GET' } },
    ]

    requests.each do |options|
      result = read_suggestions(**options)
      expect(auth_labels).to be_empty
      expect(result).to eq(read_suggestions(candidate: false, **options))
    end
  end

  it 'uses the same per-token throttle response without reading the owner', :aggregate_failures do
    freeze_time do
      key = "#{Time.now.to_i / 300}:throttle_per_token_api:#{token.id}"
      stock, native = paired do |candidate|
        MastodonRequestThrottle.cache.write(key, 300, 300)
        result = read_suggestions(candidate:)
        expect(result.first).to eq(429)
        expect(token_selects).to eq(candidate ? [:typed] : [:database])
        expect(query_labels).to eq(candidate ? [token_read] : [])
        [result, response.headers.slice('X-RateLimit-Limit', 'X-RateLimit-Remaining', 'X-RateLimit-Reset')]
      end

      expect(native).to eq(stock)
    end
  end

  it 'declines a request on a Rails-owned transaction', :aggregate_failures do
    stock = read_suggestions(candidate: false)
    ApplicationRecord.transaction do
      expect(User.exists?(user.id)).to be(true)
      expect(read_suggestions(release_connection: false)).to eq(stock)
      expect(auth_labels).to be_empty
    end
  end

  it 'does not capture or claim a token when FASP handles refresh scheduling', :aggregate_failures, feature: :fasp do
    suggested = Fabricate(:user).account
    Rails.cache.write(recommendations_key, [[suggested.id, [:featured]]], expires_in: 15.minutes)

    expect(read_suggestions.first).to eq(200)
    expect(auth_labels).to be_empty
    expect(query_labels).not_to include(profile_read)
    expect(response.headers['Mastodon-Async-Refresh']).to be_present
    expect(Fasp::FollowRecommendationWorker).to have_enqueued_sidekiq_job(user.account_id)
  end

  private

  def read_suggestions(candidate: true, url: path, credential: token.token, method: :get, extra_headers: {}, release_connection: true)
    allow(NativeApiAuth).to receive(:suggestions_request?).and_wrap_original { |check, request| candidate && check.call(request) }
    headers = { 'Accept' => 'application/json' }
    headers['Authorization'] = "Bearer #{credential}" if credential
    ApplicationRecord.connection_pool.release_connection if release_connection
    @events = capture_notifications(/\A(?:sql\.(?:active_record|qsql(?:\.(?:setting|entity_cache))?)|instantiation\.active_record)\z/) do
      public_send(method, url, headers: headers.merge(extra_headers))
    end
    [response.status, response.body, response.headers.slice('Cache-Control', 'Content-Type', 'Vary', 'ETag', 'WWW-Authenticate', 'Link')]
  end

  def with_cold_recommendations
    token # Do not let lazy token fabrication affect the shuffle seed.
    %W(#{recommendations_key} exclude_account_ids_for:#{user.account_id} exclude_domains_for:#{user.account_id}).each { |key| Rails.cache.delete(key) }
    Rails.cache.delete(Setting.cache_key('bootstrap_timeline_accounts'))
    previous_seed = srand(12_759)
    yield
  ensure
    srand(previous_seed) if previous_seed
  end

  def offer_current_page_then_replace_cache(replacement)
    fetches = 0
    allow(Rails.cache).to receive(:fetch).and_wrap_original do |fetch, key, *args, **options, &load|
      fetch.call(key, *args, **options, &load).tap do
        next unless key == recommendations_key

        fetches += 1
        Rails.cache.write(recommendations_key, replacement, expires_in: 15.minutes) if fetches == 1
      end
    end
    yield.tap { expect(fetches).to eq(1) }
  end

  def paired(&block)
    [false, true].map(&block)
  end

  def token_selects
    @events.filter_map do |event|
      if event.payload[:label] == token_read
        :typed
      elsif event.name == 'sql.active_record' && event.payload[:sql].to_s.match?(/\ASELECT .* FROM "oauth_access_tokens"/m)
        event.payload[:cached] ? :cached : :database
      end
    end
  end

  def query_labels
    @events.filter_map { |event| event.payload[:label] if event.name == 'sql.qsql' }
  end

  def auth_labels
    query_labels.grep(/\ANative(?:ApiAuth|SuggestionsAuth)Queries::/)
  end

  def after_throttle(&mutation)
    bucket = "throttle_per_token_api:#{token.id}"
    pending = true
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, discriminator, period|
      count.call(discriminator, period).tap do
        next unless discriminator == bucket && pending

        pending = false
        mutation.call
      end
    end
  end

  def commit_independently(&mutation)
    changed = Thread.new { ApplicationRecord.with_connection(prevent_permanent_checkout: true, &mutation) }.value
    raise 'interposed update did not change the fixture' unless changed == 1
  end
end
