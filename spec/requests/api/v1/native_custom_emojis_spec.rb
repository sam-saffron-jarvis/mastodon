# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native custom emojis' do
  include_context 'with API authentication', oauth_scopes: 'read'

  let(:category) { Fabricate(:custom_emoji_category, name: 'Cäts & Friends') }

  before do
    featured = Fabricate(:custom_emoji, shortcode: 'zebra', category:)
    Fabricate(:custom_emoji, shortcode: 'cat', category:)
    Fabricate(:custom_emoji, shortcode: 'other')
    Fabricate(:custom_emoji, shortcode: 'invisible', visible_in_picker: false, category:)
    Fabricate(:custom_emoji, shortcode: 'disabled', disabled: true, category:)
    Fabricate(:custom_emoji, shortcode: 'remote', domain: 'remote.example', category:)
    category.update!(featured_emoji: featured)
  end

  def read_emojis(path, request_headers)
    events = []
    observer = ->(*args) { events << args.last.slice(:endpoint, :path, :reason) }
    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') { get path, headers: request_headers }

    [[response.status, response.body, response.headers.values_at('Content-Type', 'Link', 'ETag', 'Cache-Control', 'Vary')], events]
  end

  def expect_parity(path: '/api/v1/custom_emojis', request_headers: {}, status: 200, route: :native, reason: :supported, warm_cache: false)
    Rails.cache.delete('api/v1/custom_emojis/index')
    stock, stock_events = read_emojis(path, request_headers)
    Rails.cache.delete('api/v1/custom_emojis/index') unless warm_cache
    candidate, candidate_events = read_emojis(path, request_headers.merge('X-Qsql-Native' => '1'))

    expect(stock.first).to eq(status)
    expect(stock_events).to be_empty
    expect(candidate).to eq(stock)
    expect(candidate_events).to eq(route ? [{ endpoint: :custom_emojis, path: route, reason: }] : [])
    stock
  end

  it 'serves only listed local emojis with stock asset URLs and category fields' do
    stock = expect_parity
    expect(expect_parity(request_headers: headers)).to eq(stock)
    emojis = JSON.parse(stock[1]).index_by { |emoji| emoji.fetch('shortcode') }

    expect(emojis.keys).to contain_exactly('zebra', 'cat', 'other')
    expect(emojis.fetch('zebra')).to include('category' => category.name, 'featured' => true,
                                             'url' => a_string_including('/custom_emojis/'), 'static_url' => a_string_including('/custom_emojis/'))
    expect(emojis.fetch('cat')).to include('category' => category.name, 'featured' => false)
    expect(emojis.fetch('other').keys).to contain_exactly('shortcode', 'url', 'static_url', 'visible_in_picker')
  end

  it 'keeps restricted instances and suspended viewers behind stock authorization' do
    ClimateControl.modify DISALLOW_UNAUTHENTICATED_API_ACCESS: 'true' do
      expect_parity(status: 401, route: nil)
      expect(expect_parity(request_headers: headers).last.last.split(', ')).to include('Authorization')
    end

    user.account.update!(suspended_at: Time.current)
    expect_parity(request_headers: headers, status: 403, route: nil)
  end

  it 'shares the rendered cache in either direction, with no native read on a hit' do
    stock = expect_parity(route: :fallback, reason: :cache_hit, warm_cache: true)

    Rails.cache.clear
    candidate, candidate_events = read_emojis('/api/v1/custom_emojis', { 'X-Qsql-Native' => '1' })
    expect(candidate).to eq(stock)
    expect(candidate_events).to eq([{ endpoint: :custom_emojis, path: :native, reason: :supported }])

    CustomEmoji.find_by!(shortcode: 'cat').update!(disabled: true)
    expect(read_emojis('/api/v1/custom_emojis', {}).first).to eq(stock)
  end

  it 'takes the native path with the web loader’s empty JSON GET and cookie session' do
    sign_in user
    browser_headers = { 'Accept' => '*/*', 'Content-Type' => 'application/json', 'Sec-Fetch-Site' => 'same-origin' }
    expect_parity(request_headers: browser_headers)
    expect_parity(request_headers: browser_headers, warm_cache: true, route: :fallback, reason: :cache_hit)
  end

  it 'leaves query variants on stock' do
    %w(limit=0 category=Cats category=one&category=two category[]=many category[nested]=cats format=json unknown=).each do |query|
      expect_parity(path: "/api/v1/custom_emojis?#{query}", route: :fallback, reason: :unsupported_params)
    end
  end
end
