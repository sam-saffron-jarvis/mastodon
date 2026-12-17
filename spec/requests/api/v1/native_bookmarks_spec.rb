# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed bookmarks index' do
  let(:user) { Fabricate(:user) }
  let(:viewer) { user.account }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:bookmarks') }

  def read_bookmarks(params: {}, credential: token, native: false)
    headers = {}
    headers['Authorization'] = "Bearer #{credential.token}" if credential
    headers['X-Qsql-Native'] = '1' if native
    get '/api/v1/bookmarks', headers: headers, params: params
    [response.status, response.body, response.headers['Link']]
  end

  def expect_header_ignored(normal, **)
    expect(read_bookmarks(native: true, **)).to eq(normal)
  end

  def expect_page(ids, params: {})
    stock = read_bookmarks(params:)
    expect(stock.first).to eq(200)
    expect(JSON.parse(stock[1]).pluck('id')).to eq(ids.map(&:to_s))
    expect_header_ignored(stock, params:)
  end

  def expected_page(bookmarks, params)
    lower = params[:min_id] || params[:since_id]
    upper = params[:max_id]
    eligible = bookmarks.select { |row| (!lower || row.id > lower) && (!upper || row.id < upper) }
    limit = params.fetch(:limit).abs
    page = params[:min_id] ? eligible.first(limit).reverse : eligible.reverse.first(limit)
    page.map(&:status_id)
  end

  it 'reads the typed page regardless of the legacy header' do
    Fabricate(:bookmark, account: viewer)

    [false, true].each do |native|
      events = capture_notifications(/\A(?:sql\.qsql|native\.web_client_read)\z/) { read_bookmarks(native:) }
      expect(events.map(&:name)).to_not include('native.web_client_read')
      expect(events.map { |event| event.payload[:label] }).to include('Bookmarks::Queries::PageDown')
    end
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
    expect_header_ignored(stock)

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

  it 'dispatches combined bounds with the min cursor taking precedence and keeps bookmark Link cursors', :aggregate_failures do
    first, second, third = Fabricate.times(3, :bookmark, account: viewer)
    events = capture_notifications('sql.qsql') do
      read_bookmarks(params: { limit: 1, min_id: first.id, max_id: third.id, since_id: third.id })
    end
    expect(response).to have_http_status(200)
    expect(response.parsed_body.pluck('id')).to eq([second.status_id.to_s])
    expect(events.map { |event| event.payload[:label] }).to include('Bookmarks::Queries::PageUp[after,before]')
    expect(response).to include_pagination_headers(
      next: api_v1_bookmarks_url(limit: 1, max_id: second.id),
      prev: api_v1_bookmarks_url(limit: 1, min_id: second.id)
    )
  end

  it 'preserves the existing empty-page pagination error for limit zero' do
    expect { read_bookmarks(params: { limit: 0, min_id: '0' }) }.to raise_error(NoMethodError) do |error|
      expect(error.name).to eq(:id)
      expect(error.receiver).to be_nil
    end
  end

  it 'ignores the old header for extra or malformed params', :aggregate_failures do
    Fabricate(:bookmark, account: viewer)
    [{ source: true }, { min_id: ['1'] }, { max_id: '1abc' }, { since_id: '1abc' }].each do |params|
      expect_header_ignored(read_bookmarks(params:), params:)
    end
  end

  it 'preserves authorization and viewer eligibility checks', :aggregate_failures do
    Fabricate(:bookmark, account: viewer)
    wrong_scope = Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:follows')
    [nil, wrong_scope].zip([401, 403]).each do |credential, status|
      stock = read_bookmarks(credential:)
      expect(stock.first).to eq(status)
      expect_header_ignored(stock, credential:)
    end

    viewer.update!(suspended_at: Time.current)
    stock = read_bookmarks
    expect(stock.first).to eq(403)
    expect_header_ignored(stock)
  end

  it 'renders a collection entry regardless of the legacy header' do
    status = Fabricate(:status, account: viewer)
    collection = Fabricate(:collection, account: viewer)
    Fabricate(:tagged_object, status:, object: collection)
    Fabricate(:bookmark, account: viewer, status:)

    stock = read_bookmarks
    expect(JSON.parse(stock[1]).pluck('id')).to eq([status.id.to_s])
    expect_header_ignored(stock)
  end
end
