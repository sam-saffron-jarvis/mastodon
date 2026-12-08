# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native suggestions' do
  include_context 'with API authentication', oauth_scopes: 'read:accounts'

  let(:path) { '/api/v2/suggestions?limit=20' }
  let(:recommendations_key) { "follow_recommendations/#{user.account_id}" }

  def read_suggestions(url, native: false, method: :get, extra_headers: {}, cold: false)
    request_headers = headers.merge(extra_headers)
    request_headers['X-Qsql-Native'] = '1' if native
    events = []
    observer = ->(*args) { events << args.last.values_at(:endpoint, :path, :reason) }
    if cold
      %W(#{recommendations_key} exclude_account_ids_for:#{user.account_id} exclude_domains_for:#{user.account_id}).each { |key| Rails.cache.delete(key) }
      Rails.cache.delete(Setting.cache_key('bootstrap_timeline_accounts'))
      previous_seed = srand(12_030)
    end

    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') { public_send(method, url, headers: request_headers) }

    [[response.status, response.body, response.headers.values_at('Content-Type', 'Link', 'ETag', 'Cache-Control', 'Vary', 'Mastodon-Async-Refresh')], events]
  ensure
    srand(previous_seed) if previous_seed
  end

  def expect_parity(url: path, route: :native, reason: :supported, status: 200, cold: false, **options)
    stock, stock_events = read_suggestions(url, cold:, **options)
    native, native_events = read_suggestions(url, native: true, cold:, **options)

    expect(stock.first).to eq(status)
    expect(stock_events).to be_empty
    expect(native).to eq(stock)
    expect(native_events).to eq(route ? [[:suggestions, route, reason]] : [])
    JSON.parse(stock[1]) if status == 200 && !stock[1].empty?
  end

  def add_global(account, reason: %w(most_followed most_interactions), language: 'en', rank: 1)
    AccountSummary.create!(account:, language:)
    FollowRecommendation.insert_all!([{ account_id: account.id, rank:, reason: }])
  end

  it 'builds a cold, nonempty, multi-source cache and preserves merged sources, exclusions, and profile bytes' do
    featured = Fabricate(:account, note: 'See https://example.org/friends', fields: [{ name: 'Work', value: 'https://example.org' }])
    global = Fabricate(:remote_account)
    wrong_domain = Fabricate(:remote_account, domain: 'blocked.example')
    suppressed = Fabricate(:remote_account)
    hidden = Fabricate(:account, hide_collections: true)
    hidden_friend = Fabricate(:remote_account)
    friend = Fabricate(:account, hide_collections: false)
    rejected = Fabricate(:account)
    Setting.bootstrap_timeline_accounts = " @#{featured.username.upcase}@#{Rails.configuration.x.local_domain}, #{rejected.acct}, "
    user.account.follow!(friend)
    user.account.follow!(hidden)
    friend.follow!(featured)
    hidden.follow!(hidden_friend)
    user.account.block!(rejected)
    user.account.block_domain!(wrong_domain.domain)
    [featured, global, wrong_domain, suppressed].each_with_index { |account, index| add_global(account, rank: 20 - index) }
    FollowRecommendationSuppression.create!(account: suppressed)

    suggestions = expect_parity(cold: true).index_by { |entry| entry.dig('account', 'id') }
    expect(suggestions.keys).to match_array([featured.id.to_s, global.id.to_s])
    expect(suggestions.fetch(featured.id.to_s)).to include('source' => 'staff', 'sources' => %w(featured friends_of_friends most_followed most_interactions))
    expect(suggestions.fetch(global.id.to_s)).to include('source' => 'global', 'sources' => %w(most_followed most_interactions))
    expect(Rails.cache.read(recommendations_key).to_h.fetch(featured.id)).to eq(%i(featured friends_of_friends most_followed most_interactions))
  end

  it 'reuses the ordered warm cache, including missing accounts, and preserves the exact request boundary' do
    local = Fabricate(:account, note: 'A local suggestion')
    remote = Fabricate(:remote_account, note: '<p>A remote suggestion</p>')
    [local, remote].each { |account| account.account_stat.update!(followers_count: 7, following_count: 3) }
    random = Random.new(92_743)
    6.times do
      entries = [[local.id, %i(featured)], [remote.id, %i(most_interactions friends_of_friends)], [-100, %i(fasp)]]
      Rails.cache.write(recommendations_key, entries.shuffle(random:))
      expect(expect_parity.pluck('account').pluck('id')).to eq(Rails.cache.read(recommendations_key).map(&:first).reject(&:negative?).map(&:to_s))
    end

    %w(?limit=01 ?limit=-20 ?limit=80 ?limit=20&offset=0 ?offset=-1 ?limit=%32%30 ?limit=20&max_id=1 ?limit=20&limit=20).each do |suffix|
      expect_parity(url: "/api/v2/suggestions#{suffix}", route: :fallback, reason: :unsupported_params)
    end
    expect_parity(url: '/api/v2/suggestions.json?limit=20', route: nil, status: 404)
    expect_parity(url: '/api/v2/suggestions', route: :fallback, reason: :unsupported_params)
    expect_parity(url: '/api/v2/suggestions/?limit=20', route: :fallback, reason: :unsupported_params)
    expect_parity(method: :head, route: :fallback, reason: :unsupported_method)
  end

  it 'leaves a tied global cutoff to the stock query' do
    accounts = Array.new(AccountSuggestions::BATCH_SIZE + 1) do |i|
      { username: "ranked#{i}", domain: 'rank.example', uri: "https://rank.example/users/ranked#{i}", discoverable: true }
    end
    ids = Account.insert_all!(accounts).rows.flatten
    AccountSummary.insert_all!(ids.map { |account_id| { account_id:, language: 'en' } })
    FollowRecommendation.insert_all!(ids.map { |account_id| { account_id:, rank: 3, reason: ['most_followed'] } })

    expect(expect_parity(cold: true, route: :fallback, reason: :ambiguous_rank_cutoff).size).to eq(20)
  end

  it 'keeps Elasticsearch cold source behavior on stock' do
    user # Create the fixture before enabling Chewy behavior.
    allow(Chewy).to receive(:enabled?).and_return(true)
    expect_parity(cold: true, route: :fallback, reason: :elasticsearch)
  end

  it 'keeps FASP refresh scheduling and follow-up headers on stock', feature: :fasp do
    _response, events = read_suggestions(path, native: true)
    expect(events).to eq([[:suggestions, :fallback, :fasp]])
    expect(response).to have_http_status(:ok)
    expect(response.headers['Mastodon-Async-Refresh']).to be_present
    expect(Fasp::FollowRecommendationWorker).to have_enqueued_sidekiq_job(user.account_id)

    expect_parity(route: :fallback, reason: :fasp, extra_headers: { 'Mastodon-Async-Refresh-Id' => 'already-refreshing' })
  end
end
