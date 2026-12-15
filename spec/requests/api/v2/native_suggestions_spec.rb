# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Suggestion sources and pagination' do
  include_context 'with API authentication', oauth_scopes: 'read:accounts'

  let(:path) { '/api/v2/suggestions?limit=20' }
  let(:recommendations_key) { "follow_recommendations/#{user.account_id}" }

  def read_suggestions(url: path, extra_headers: {}, method: :get)
    public_send(method, url, headers: headers.merge(extra_headers))
    response.parsed_body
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

    suggestions = read_suggestions.index_by { |entry| entry.dig('account', 'id') }
    expect(suggestions.keys).to match_array([featured.id.to_s, global.id.to_s])
    expect(suggestions.fetch(featured.id.to_s)).to include('source' => 'staff', 'sources' => %w(featured friends_of_friends most_followed most_interactions))
    expect(suggestions.fetch(global.id.to_s)).to include('source' => 'global', 'sources' => %w(most_followed most_interactions))
    expect(Rails.cache.read(recommendations_key).to_h.fetch(featured.id)).to eq(%i(featured friends_of_friends most_followed most_interactions))
  end

  it 'reuses the ordered warm cache, including missing accounts, and preserves the exact request boundary' do
    local = Fabricate(:account, note: 'A local suggestion')
    remote = Fabricate(:remote_account, note: '<p>A remote suggestion</p>')
    [local, remote].each { |account| account.account_stat.update!(followers_count: 7, following_count: 3) }
    entries = [[local.id, %i(featured)], [-100, %i(fasp)], [remote.id, %i(most_interactions friends_of_friends)]]
    Rails.cache.write(recommendations_key, entries)

    expect(read_suggestions.pluck('account').pluck('id')).to eq([local.id.to_s, remote.id.to_s])
    expect(read_suggestions(url: '/api/v2/suggestions?offset=1&limit=2').pluck('account').pluck('id')).to eq([remote.id.to_s])
    expect(read_suggestions(url: '/api/v2/suggestions?offset=-1').pluck('account').pluck('id')).to eq([remote.id.to_s])
    expect(read_suggestions(url: '/api/v2/suggestions?offset=99')).to eq([])
    expect(read_suggestions(url: '/api/v2/suggestions/?limit=01').pluck('account').pluck('id')).to eq([local.id.to_s])
    expect(read_suggestions(url: '/api/v2/suggestions?limit=20&max_id=1')).to eq(read_suggestions)
    read_suggestions(method: :head)
    expect(response).to have_http_status(:ok)
    expect(response.body).to be_empty
    expect(Rails.cache.read(recommendations_key)).to eq(entries)
  end

  it 'keeps the per-source limit and page size even for tied global scores' do
    accounts = Array.new(AccountSuggestions::BATCH_SIZE + 1) do |i|
      { username: "ranked#{i}", domain: 'rank.example', uri: "https://rank.example/users/ranked#{i}", discoverable: true }
    end
    ids = Account.insert_all!(accounts).rows.flatten
    AccountSummary.insert_all!(ids.map { |account_id| { account_id:, language: 'en' } })
    FollowRecommendation.insert_all!(ids.map { |account_id| { account_id:, rank: 3, reason: ['most_followed'] } })

    body = read_suggestions
    ids_in_cache = Rails.cache.read(recommendations_key).map(&:first)
    expect(ids_in_cache.size).to eq(AccountSuggestions::BATCH_SIZE)
    expect(ids - ids_in_cache).to have_attributes(size: 1)
    expect(body.pluck('account').pluck('id')).to eq(ids_in_cache.take(20).map(&:to_s))
  end

  it 'passes freshly followed IDs to the Elasticsearch source and applies eligibility to its hits' do
    followed = Fabricate(:remote_account)
    eligible = Fabricate(:remote_account)
    excluded = Fabricate(:remote_account, discoverable: false)
    user.account.follow!(followed)
    allow(Chewy).to receive(:enabled?).and_return(true)
    query = double(:similar_profiles_query)
    hits = double(:similar_profiles_hits)
    expect(AccountSuggestions::SimilarProfilesSource::QueryBuilder).to receive(:new).with([followed.id], user.account).and_return(query)
    expect(query).to receive(:build).and_return(hits)
    expect(hits).to receive(:limit).with(AccountSuggestions::BATCH_SIZE).and_return(hits)
    expect(hits).to receive(:hits).and_return([{ '_id' => eligible.id.to_s }, { '_id' => excluded.id.to_s }])

    expect(read_suggestions).to contain_exactly(include('sources' => ['similar_to_recently_followed'], 'account' => include('id' => eligible.id.to_s)))
  end

  it 'schedules FASP refresh only on the initial request', feature: :fasp do
    Fasp::FollowRecommendationWorker.clear
    read_suggestions(extra_headers: { 'Mastodon-Async-Refresh-Id' => 'prior-refresh' })
    expect(response).to have_http_status(:ok)
    expect(response.headers['Mastodon-Async-Refresh']).to be_nil
    expect(Fasp::FollowRecommendationWorker).not_to have_enqueued_sidekiq_job

    read_suggestions
    expect(response).to have_http_status(:ok)
    expect(response.headers['Mastodon-Async-Refresh']).to be_present
    expect(Fasp::FollowRecommendationWorker).to have_enqueued_sidekiq_job(user.account_id)
  end
end
