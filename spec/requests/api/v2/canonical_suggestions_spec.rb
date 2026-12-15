# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Suggestion response and authorization boundaries' do
  let(:path) { '/api/v2/suggestions?limit=20' }
  let(:user) { Fabricate(:user, current_sign_in_at: Time.current) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:accounts', last_used_at: Time.current) }
  let(:recommendations_key) { "follow_recommendations/#{user.account_id}" }
  let(:profile_read) { 'AccountSuggestions::Queries::Profiles' }

  before { Rails.cache.write(recommendations_key, [], expires_in: 15.minutes) }

  it 'does not load profiles or run sources on a warm empty page', :aggregate_failures do
    labels = read_suggestions

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq([])
    expect(suggestion_reads(labels)).to be_empty
    expect(Rails.cache.read(recommendations_key)).to eq([])
  end

  it 'fills the cache from the sources and renders a page in cached order in one profile read', :aggregate_failures do
    role = Fabricate(:user_role, highlighted: true, color: '#335577')
    first = Fabricate(:user, role:, account_attributes: { note: 'See https://example.org' }).account
    second = Fabricate(:remote_account)
    hidden = Fabricate(:account)
    friend = Fabricate(:account, hide_collections: false)
    user.account.follow!(friend)
    friend.follow!(first)
    user.account.block!(hidden)
    AccountSummary.create!(account_id: second.id, language: 'en')
    FollowRecommendation.create!(account_id: second.id, rank: 1, reason: %w(most_followed most_interactions))
    Setting.bootstrap_timeline_accounts = [first.acct, hidden.acct].join(',')
    Setting.noindex = true
    first.account_stat.update!(followers_count: 23)
    Rails.cache.delete(recommendations_key)

    labels = read_suggestions
    expect(response).to have_http_status(:ok)
    cache = Rails.cache.read(recommendations_key)
    expect(cache.to_h).to eq(first.id => %i(featured friends_of_friends), second.id => %i(most_followed most_interactions))
    expect(response.parsed_body.pluck('account').pluck('id')).to eq(cache.map { |id, _| id.to_s })
    expect(response.parsed_body).to include(including_first_profile(first, role))
    expect(suggestion_reads(labels)).to eq(%w(ExcludedIds ExcludedDomains Featured FriendsOfFriends RecentFollows Global Profiles).map { |name| "AccountSuggestions::Queries::#{name}" })

    body = response.parsed_body
    expect(suggestion_reads(read_suggestions)).to eq([profile_read])
    expect(response.parsed_body).to eq(body)

    user.account.follow!(first)
    expect(Rails.cache.read(recommendations_key)).to be_nil
    read_suggestions
    expect(response.parsed_body.pluck('account').pluck('id')).to eq([second.id.to_s])
  end

  it 'renders mixed profiles and misses without a second page fetch', :aggregate_failures do
    locked = Fabricate(:user, account_attributes: { locked: true, discoverable: true }).account
    remote = Fabricate(:remote_account, note: '<p>Keep the visible row</p>')
    mention = Fabricate(:account, note: "Hello @#{user.account.username}")
    missing = -100
    ordered = [[locked.id, [:featured]], [missing, [:featured]], [mention.id, [:friends_of_friends]], [remote.id, [:most_followed]]]
    Rails.cache.write(recommendations_key, ordered)

    labels = read_suggestions
    profiles = response.parsed_body.pluck('account')
    expect(profiles.pluck('id')).to eq([locked.id, mention.id, remote.id].map(&:to_s))
    expect(profiles[0]).to include('locked' => true, 'feature_approval' => include('current_user' => 'denied'))
    expect(profiles[1].fetch('note')).to include('class="u-url mention"')
    expect(profiles[2].fetch('note')).to include('Keep the visible row')
    expect(suggestion_reads(labels)).to eq([profile_read])
    expect(Rails.cache.read(recommendations_key)).to eq(ordered)
  end

  it 'does not fetch recommendations on scope denial but still tracks token use', :aggregate_failures do
    token.update_columns(last_used_at: nil, last_used_ip: nil, scopes: 'write:accounts')
    expect(Rails.cache).not_to receive(:fetch).with(recommendations_key, any_args)

    freeze_time do
      expect(suggestion_reads(read_suggestions(extra_headers: { 'REMOTE_ADDR' => '192.0.2.10' }))).to be_empty
      expect(response).to have_http_status(403)
      expect(token.reload).to have_attributes(last_used_at: Time.current, last_used_ip: IPAddr.new('192.0.2.10'))
    end
  end

  it 'keeps ownerless and invalid credentials out of selection', :aggregate_failures do
    token.update_columns(resource_owner_id: nil)
    expect(suggestion_reads(read_suggestions)).to be_empty
    expect(response).to have_http_status(422)
    expect(suggestion_reads(read_suggestions(credential: 'not-a-suggestions-token'))).to be_empty
    expect(response).to have_http_status(401)
  end

  it 'observes a bearer revoked after rate limit classification before selecting recommendations', :clean_committed_records, use_transactional_tests: false do
    after_throttle { token.update_column(:revoked_at, Time.current) }

    expect(suggestion_reads(read_suggestions)).to be_empty
    expect(response).to have_http_status(401)
    expect(token.reload.revoked_at).to be_present
  end

  it 'reads the controller credential after throttle processing', :aggregate_failures do
    replacement = Fabricate(:accessible_access_token, resource_owner_id: nil, scopes: 'read:accounts')
    allow(MastodonRequestThrottle::Request).to receive(:new).and_wrap_original do |build, *args|
      build.call(*args).tap { |request| @throttle_request = request }
    end
    after_throttle { @throttle_request.set_header('HTTP_AUTHORIZATION', "Bearer #{replacement.token}") }

    expect(suggestion_reads(read_suggestions)).to be_empty
    expect(response).to have_http_status(422)
  end

  it 'reads the current account after token last-use tracking', :aggregate_failures do
    token.update_columns(last_used_at: nil)
    observe_query('DoorkeeperQueries::AccessTokenQueries::UpdateAll') do
      user.account.update_columns(suspended_at: Time.current)
    end

    expect(suggestion_reads(read_suggestions)).to be_empty
    expect(response).to have_http_status(403)
    expect(token.reload.last_used_at).to be_present
  end

  it 'reads the role after the 2FA credential check', :aggregate_failures do
    role = Fabricate(:user_role, require_2fa: false)
    user.update_columns(role_id: role.id, otp_required_for_login: false)
    observe_query('WebauthnCredentialQueries::EnabledForUser') { role.update_columns(require_2fa: true) }

    expect(suggestion_reads(read_suggestions)).to be_empty
    expect(response).to have_http_status(403)
  end

  it 'takes the cache snapshot after authorization', :aggregate_failures do
    suggested = Fabricate(:remote_account)
    ordered = [[suggested.id, %i(most_followed friends_of_friends)], [-100, [:featured]]]
    after_throttle { Rails.cache.write(recommendations_key, ordered, expires_in: 15.minutes) }

    expect(suggestion_reads(read_suggestions)).to eq([profile_read])
    expect(response.parsed_body).to contain_exactly(include('account' => include('id' => suggested.id.to_s), 'sources' => %w(most_followed friends_of_friends)))
    expect(Rails.cache.read(recommendations_key)).to eq(ordered)
  end

  it 'rate limits requests before owner or suggestion reads', :aggregate_failures do
    freeze_time do
      key = "#{Time.now.to_i / 300}:throttle_per_token_api:#{token.id}"
      MastodonRequestThrottle.cache.write(key, 300, 300)

      labels = read_suggestions
      expect(response).to have_http_status(429)
      expect(response.headers['X-RateLimit-Remaining']).to eq('0')
      expect(labels).not_to include('UserQueries::Find')
      expect(suggestion_reads(labels)).to be_empty
    end
  end

  private

  def including_first_profile(account, role)
    include('source' => 'staff', 'sources' => %w(featured friends_of_friends), 'account' => include('id' => account.id.to_s, 'followers_count' => 23, 'noindex' => true, 'roles' => [include('id' => role.id.to_s)]))
  end

  def read_suggestions(credential: token.token, extra_headers: {})
    headers = { 'Accept' => 'application/json', 'Authorization' => "Bearer #{credential}" }
    listeners = @query_hook ? [@query_hook] : []
    begin
      listeners.each { |listener| ActiveSupport::Notifications.subscribe('sql.qsql', listener) }
      capture_notifications('sql.qsql') { get path, headers: headers.merge(extra_headers) }.filter_map { |event| event.payload[:label] }
    ensure
      listeners.each { |listener| ActiveSupport::Notifications.unsubscribe(listener) }
    end
  end

  def suggestion_reads(labels)
    labels.grep(/\AAccountSuggestions::Queries::/)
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

  def observe_query(label, &mutation)
    @query_hook = lambda do |*args|
      next unless @query_hook && args.last[:label] == label

      @query_hook = nil
      mutation.call
    end
  end
end
