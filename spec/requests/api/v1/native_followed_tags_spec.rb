# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native followed tags' do
  include_context 'with API authentication', oauth_scopes: 'read:follows'

  let(:other) { Fabricate(:account) }
  let(:unlistable) { Fabricate(:tag, name: 'secret', listable: false, usable: false) }
  let!(:follows) do
    featured_tag = Fabricate(:tag, name: 'caturday', display_name: 'Caturday')
    [Fabricate(:tag_follow, account: user.account, tag: unlistable),
     Fabricate(:tag_follow, account: user.account, tag: featured_tag),
     Fabricate(:tag_follow, account: user.account, tag: Fabricate(:tag, name: 'peaches'))]
  end

  before do
    Fabricate(:tag_follow, account: other)
    Fabricate(:featured_tag, account: user.account, tag: follows.second.tag, name: nil)
    Fabricate(:featured_tag, account: other, tag: unlistable, name: nil)
  end

  def read_tags(path, request_headers)
    events = []
    observer = ->(*args) { events << args.last.slice(:endpoint, :path, :reason) }
    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') { get path, headers: request_headers }

    [[response.status, response.body, response.headers.values_at('Content-Type', 'Link', 'ETag', 'Cache-Control', 'Vary')], events]
  end

  def expect_parity(path: '/api/v1/followed_tags', request_headers: headers, status: 200, route: :native, reason: :supported)
    stock, stock_events = read_tags(path, request_headers)
    candidate, candidate_events = read_tags(path, request_headers.merge('X-Qsql-Native' => '1'))

    expect(stock.first).to eq(status)
    expect(stock_events).to be_empty
    expect(candidate).to eq(stock)
    expect(candidate_events).to eq(route ? [{ endpoint: :followed_tags, path: route, reason: }] : [])
    JSON.parse(stock[1])
  end

  it 'returns exactly the viewer’s follows, not just listable tags or any account’s featured tags' do
    featured_tag = follows.second.tag
    featured_tag.history.add(user.account.id)
    featured_tag.history.add(other.id)
    tags = expect_parity
    expect(tags.pluck('id')).to eq(follows.reverse.map { |follow| follow.tag_id.to_s })
    expect(tags.pluck('following', 'featuring')).to eq([[true, false], [true, true], [true, false]])
    expect(tags[1].fetch('name')).to eq('Caturday')
    expect(tags[1].fetch('history').first).to include('accounts' => '2', 'uses' => '2')
    expect(response).to include_pagination_headers(prev: api_v1_followed_tags_url(since_id: follows.last.id))
  end

  it 'keeps both stock links on a full no-query page and follows the emitted next link' do
    tags = Tag.insert_all!((1..98).map { |n| { name: "fixture#{n}" } }, returning: %w(id))
    TagFollow.insert_all!(tags.map { |tag| { account_id: user.account.id, tag_id: tag.fetch('id') } })
    newest = TagFollow.where(account: user.account).order(id: :desc).first

    expect(expect_parity.size).to eq(100)
    next_url = api_v1_followed_tags_url(max_id: follows.second.id)
    expect(response).to include_pagination_headers(prev: api_v1_followed_tags_url(since_id: newest.id), next: next_url)
    expect(expect_parity(path: next_url, route: :fallback, reason: :unsupported_params).pluck('id')).to eq([follows.first.tag_id.to_s])
  end

  it 'preserves cursor ordering, cutoff precedence and unsupported query shapes' do
    older, middle, newer = follows.map(&:id)
    cases = {
      "limit=1&max_id=#{newer}" => [1],
      "limit=1&min_id=#{older}&max_id=#{newer}&since_id=#{newer}" => [1],
      "since_id=#{older}" => [2, 1],
      "min_id=#{newer}" => [],
      'limit=-1' => [2],
      'limit=1&limit=2' => [2, 1],
      "max_id=#{middle}&since_id=" => [0],
      'max_id[]=123&min_id[nested]=1' => [2, 1, 0],
      'unknown=true&format=json' => [2, 1, 0],
    }

    cases.each do |query, indexes|
      tags = expect_parity(path: "/api/v1/followed_tags?#{query}", route: :fallback, reason: :unsupported_params)
      expect(tags.pluck('id')).to eq(indexes.map { |index| follows[index].tag_id.to_s })
    end
  end

  it 'preserves stock behavior for a zero-sized page' do
    ['/api/v1/followed_tags?limit=0', '/api/v1/followed_tags?limit=garbage'].each do |path|
      expect { read_tags(path, headers) }.to raise_error(NoMethodError, /undefined method 'id'/)
      expect { read_tags(path, headers.merge('X-Qsql-Native' => '1')) }.to raise_error(NoMethodError, /undefined method 'id'/)
    end
  end

  it 'matches stock for deterministically randomized positive limits and cursor combinations' do
    random = Random.new(42)
    ids = follows.map(&:id) + [nil, 1, follows.last.id + 1]

    12.times do
      query = { limit: random.rand(1..5), max_id: ids.sample(random:), since_id: ids.sample(random:), min_id: ids.sample(random:) }.compact
      expect_parity(path: api_v1_followed_tags_path(query), route: :fallback, reason: :unsupported_params)
    end
  end

  it 'keeps missing, wrong-scope and suspended credentials on stock' do
    expect_parity(request_headers: {}, status: 401, route: nil)
    write_token = Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:follows')
    expect_parity(request_headers: { 'Authorization' => "Bearer #{write_token.token}" }, status: 403, route: nil)

    user.account.update!(suspended_at: Time.current)
    expect_parity(status: 403, route: nil)
  end
end
