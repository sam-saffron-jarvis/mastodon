# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native bookmarks index' do
  let(:user) { Fabricate(:user) }
  let(:viewer) { user.account }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:bookmarks') }

  def read_bookmarks(params: {}, credential: token, native: false)
    headers = {}
    headers['Authorization'] = "Bearer #{credential.token}" if credential
    headers['X-Qsql-Native'] = '1' if native
    events = []
    observer = ->(*args) { events << args.last }
    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') do
      get '/api/v1/bookmarks', headers:, params:
    end
    [response.status, response.body, response.headers['Link'], events]
  end

  def expect_parity(stock, path: :native, reason: :supported, **)
    events = path ? [{ endpoint: :bookmarks, path:, reason: }] : []
    expect(stock.last).to be_empty
    expect(read_bookmarks(native: true, **)).to eq(stock.first(3) + [events])
  end

  def expect_page(ids, params: {})
    stock = read_bookmarks(params:)
    expect(stock.first).to eq(200)
    expect(JSON.parse(stock[1]).pluck('id')).to eq(ids.map(&:to_s))
    expect_parity(stock, params:)
  end

  def expected_page(bookmarks, params)
    lower = params[:min_id] || params[:since_id]
    upper = params[:max_id]
    eligible = bookmarks.select { |row| (!lower || row.id > lower) && (!upper || row.id < upper) }
    limit = params.fetch(:limit).abs
    page = params[:min_id] ? eligible.first(limit).reverse : eligible.reverse.first(limit)
    page.map(&:status_id)
  end

  it 'returns the stored statuses, not a public timeline, in descending bookmark order', :aggregate_failures do
    direct = Fabricate(:status, account: viewer, visibility: :direct, text: 'A direct post & details')
    author = Fabricate(:remote_account, silenced: true)
    private_post = Fabricate(:status, account: author, visibility: :private, text: '<p>A followers-only post</p>')
    viewer.mute!(author)
    removed = Fabricate(:status)
    other = Fabricate(:bookmark)
    first = Fabricate(:bookmark, account: viewer, status: private_post)
    last = Fabricate(:bookmark, account: viewer, status: direct)
    Fabricate(:bookmark, account: viewer, status: removed)
    Fabricate(:favourite, account: viewer, status: private_post)
    removed.discard!

    stock = read_bookmarks
    body = JSON.parse(stock[1])
    expect(stock.first).to eq(200)
    expect(body.pluck('id', 'visibility', 'bookmarked', 'favourited')).to eq([
                                                                               [direct.id.to_s, 'direct', true, false],
                                                                               [private_post.id.to_s, 'private', true, true],
                                                                             ])
    expect(body.pluck('id')).to_not include(other.status_id.to_s)
    expect_parity(stock)

    expect_page([direct.id, private_post.id], params: { limit: 2 })
    expect(response).to include_pagination_headers(
      next: api_v1_bookmarks_url(limit: 2, max_id: first.id),
      prev: api_v1_bookmarks_url(limit: 2, min_id: last.id)
    )
  end

  it 'matches a manually seeded matrix of exclusive bidirectional cursors', :aggregate_failures do
    rng = Random.new(18_024)
    posts = %i(public unlisted private direct public private unlisted).map.with_index do |visibility, index|
      Fabricate(:status, account: viewer, visibility:, text: "Seeded post #{index}", created_at: Time.utc(2026, 1, 2, 3, 4, index))
    end
    bookmarks = posts.shuffle(random: rng).map { |status| Fabricate(:bookmark, account: viewer, status:) }
    posts[2].discard!
    cursors = [0, (2**63) - 1, *bookmarks.map(&:id)]

    24.times do |iteration|
      limit = rng.rand(1..5)
      params = { limit: iteration.even? ? limit : -limit }
      %i(max_id since_id min_id).each { |key| params[key] = cursors.sample(random: rng) if rng.rand(2).zero? }
      eligible = bookmarks.reject { |row| row.status_id == posts[2].id }
      expect_page(expected_page(eligible, params), params:)
    end
  end

  it 'keeps unknown or malformed shapes on stock', :aggregate_failures do
    Fabricate(:bookmark, account: viewer)
    [{ source: true }, { min_id: ['1'] }, { max_id: '1abc' }, { since_id: '1abc' }].each do |params|
      expect_parity(read_bookmarks(params:), path: :fallback, reason: :unsupported_params, params:)
    end
  end

  it 'leaves authorization and viewer eligibility checks ahead of dispatch', :aggregate_failures do
    Fabricate(:bookmark, account: viewer)
    wrong_scope = Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:follows')
    [nil, wrong_scope].zip([401, 403]).each do |credential, status|
      stock = read_bookmarks(credential:)
      expect(stock.first).to eq(status)
      expect_parity(stock, path: nil, credential:)
    end

    viewer.update!(suspended_at: Time.current)
    stock = read_bookmarks
    expect(stock.first).to eq(403)
    expect_parity(stock, path: nil)
  end

  it 'falls back if a nonempty page cannot use the native renderer' do
    status = Fabricate(:status, account: viewer)
    collection = Fabricate(:collection, account: viewer)
    Fabricate(:tagged_object, status:, object: collection)
    Fabricate(:bookmark, account: viewer, status:)

    stock = read_bookmarks
    expect(JSON.parse(stock[1]).pluck('id')).to eq([status.id.to_s])
    expect_parity(stock, path: :fallback, reason: :unsupported_load)
  end
end
