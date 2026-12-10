# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Direct bookmarks index', :clean_committed_records, use_transactional_tests: false do
  let(:path) { '/api/v1/bookmarks' }
  let(:user) { Fabricate(:user, current_sign_in_at: Time.current) }
  let(:viewer) { user.account }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:bookmarks', last_used_at: Time.current) }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:pool) { ApplicationRecord.connection_pool }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    headers
    allow(NativeBookmarkPage).to receive(:request?).and_wrap_original do |predicate, request|
      predicate.call(request) unless @stock_bookmark_index
    end
  end

  def read_page(request_path = path, request_headers: headers, stock: false, method: :get)
    pool.release_connection unless pool.active_connection&.transaction_open?
    @stock_bookmark_index = stock
    @sql_events = capture_notifications(/\Asql\.(?:active_record|qsql(?:\.(?:setting|entity_cache))?)\z/) do
      public_send(method, request_path, headers: { 'Accept' => 'application/json' }.merge(request_headers))
    end
    [response.status, response.body, response.headers.slice('Content-Type', 'Link', 'Cache-Control', 'Vary', 'WWW-Authenticate')]
  end

  def auth_queries(events = @sql_events)
    events.filter_map { |event| event.payload[:label] if event.name == 'sql.qsql' }.grep(/\ANativeApiAuthQueries::/)
  end

  it 'matches the complete first page with zero Rails SQL, instantiation notifications or checkouts', :aggregate_failures do
    remote = Fabricate(:remote_account, silenced: true)
    private_status = Fabricate(:status, account: remote, visibility: :private, text: '<p>Still bookmarked.</p>')
    direct_status = Fabricate(:status, account: viewer, visibility: :direct, text: 'A direct post & details')
    viewer.mute!(remote)
    Fabricate(:favourite, account: viewer, status: private_status)
    first_bookmark = Fabricate(:bookmark, account: viewer, status: direct_status)
    last_bookmark = Fabricate(:bookmark, account: viewer, status: private_status)
    removed = Fabricate(:bookmark, account: viewer)
    removed.status.discard!
    Fabricate(:bookmark)

    Rails.cache.clear
    stock = read_page(stock: true)
    expect(stock.first).to eq(200)
    expect(JSON.parse(stock[1]).pluck('id', 'visibility', 'bookmarked', 'favourited')).to eq([
                                                                             [private_status.id.to_s, 'private', true, true],
                                                                             [direct_status.id.to_s, 'direct', true, false],
                                                                           ])
    expect(response).to include_pagination_headers(prev: api_v1_bookmarks_url(min_id: last_bookmark.id))
    expect(response.headers['Link']).not_to include("max_id=#{first_bookmark.id}")

    Rails.cache.clear
    pool.release_connection
    expect(pool.active_connection?).to be_falsey
    expect(pool).not_to receive(:checkout)
    events = capture_notifications(/\A(?:sql\.(?:active_record|qsql(?:\.(?:setting|entity_cache))?)|instantiation\.active_record)\z/) do
      expect(read_page).to eq(stock)
    end
    expect(events.map(&:name).uniq).to include('sql.qsql')
    expect(events.map(&:name).grep(/active_record/)).to be_empty
    expect(events.filter_map { |event| event.payload[:label] }).to include('BookmarkQueries::PageDown', 'HomeStatusPageQueries::Payloads')
    expect(auth_queries(events)).to eq(%w(
      NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner NativeApiAuthQueries::FindEveryone
    ))
  end

  it 'preserves the empty page and its missing Link header' do
    stock = read_page(stock: true)
    expect(stock.first(2)).to eq([200, '[]'])
    expect(response.headers['Link']).to be_nil
    expect(read_page).to eq(stock)
  end

  it 'sets both bookmark-ID links on a full default page', :aggregate_failures do
    older, *bookmarks = Fabricate.times(21, :bookmark, account: viewer)
    stock = read_page(stock: true)
    expect(JSON.parse(stock[1]).pluck('id')).to eq(bookmarks.reverse.map { |bookmark| bookmark.status_id.to_s })
    expect(read_page).to eq(stock)
    expect(response).to include_pagination_headers(next: api_v1_bookmarks_url(max_id: bookmarks.first.id), prev: api_v1_bookmarks_url(min_id: bookmarks.last.id))

    expect(read_page("#{path}?max_id=#{bookmarks.first.id}").first).to eq(200)
    expect(response.parsed_body.pluck(:id)).to eq([older.status_id.to_s])
    expect(auth_queries).to be_empty
    expect(read_page("#{path}?min_id=#{bookmarks.last.id}").first(2)).to eq([200, '[]'])
    expect(auth_queries).to be_empty
  end

  it 'keeps stock dispatch for alternate request and connection shapes', :aggregate_failures do
    bookmark = Fabricate(:bookmark, account: viewer)
    expect(NativeBookmarkPage).not_to receive(:load)
    ["?max_id=#{bookmark.id}", '?limit=-1&min_id=0&since_id=9223372036854775807', '?limit=1&limit=2',
     '?since_id[]=0', '?source=true', '?max_id=1abc'].each do |query|
      stock = read_page(path + query, stock: true)
      events = capture_notifications('sql.qsql') { expect(read_page(path + query)).to eq(stock) }
      expect(auth_queries(events)).to be_empty
    end

    events = capture_notifications('sql.qsql') do
      cookie_headers = headers.merge('Cookie' => 'bookmark-probe=present')
      expect(read_page(request_headers: cookie_headers)).to eq(read_page(request_headers: cookie_headers, stock: true))
      expect(read_page(method: :head)).to eq(read_page(method: :head, stock: true))
      expect(read_page(path + '/')).to eq(read_page(path + '/', stock: true))
      ClimateControl.modify REPLICA_DB_NAME: 'bookmark-replica-probe' do
        expect(read_page).to eq(read_page(stock: true))
      end
      ActiveRecord::Base.connected_to(role: :writing, prevent_writes: true) do
        expect(read_page).to eq(read_page(stock: true))
      end
      ApplicationRecord.transaction(requires_new: true) do
        expect(read_page).to eq(read_page(stock: true))
      end
    end
    expect(auth_queries(events)).to be_empty
  end

  it 'uses Doorkeeper and the published page when a snapshot cannot be captured', :aggregate_failures do
    Fabricate(:bookmark, account: viewer)
    stock = read_page(stock: true)
    expect(stock.first).to eq(200)
    expect(token_selects).to eq([:stock])

    allow(NativeApiAuth).to receive(:capture_request_token).and_return(nil)
    expect(NativeBookmarkPage).not_to receive(:load)
    expect(read_page).to eq(stock)
    expect(token_selects).to eq([:stock])
    expect(auth_queries).to be_empty
  end

  it 'uses the stock serializer for a featured collection', :aggregate_failures do
    status = Fabricate(:status, account: viewer)
    Fabricate(:tagged_object, status:, object: Fabricate(:collection, account: viewer))
    Fabricate(:bookmark, account: viewer, status:)
    stock = read_page(stock: true)
    expect(JSON.parse(stock[1]).sole.fetch('tagged_collections')).not_to be_empty

    expect(NativeBookmarkPage).to receive(:load).and_call_original
    expect(BookmarkRepository).not_to receive(:page)
    expect(read_page).to eq(stock)
  end

  def token_selects
    @sql_events.filter_map do |event|
      if event.payload[:label] == 'NativeApiAuthQueries::RequestToken'
        :snapshot
      elsif event.name == 'sql.active_record' && !event.payload[:cached] && event.payload[:sql].to_s.match?(/\ASELECT .*?FROM "oauth_access_tokens"/m)
        :stock
      end
    end
  end

  def after_throttle(&mutation)
    bucket = "throttle_per_token_api:#{token.id}"
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
      count.call(key, period).tap { mutation.call if key == bucket }
    end
  end

  def expect_rejection(status, request_headers: headers, reads: [:snapshot])
    stock = read_page(request_headers:, stock: true)
    expect(stock.first).to eq(status)
    expect(token_selects).to eq(reads.empty? ? [] : [:stock])
    expect(read_page(request_headers:)).to eq(stock)
    expect(token_selects).to eq(reads)
    expect(@sql_events.filter_map { |event| event.payload[:label] }).not_to include('BookmarkQueries::PageDown')
  end

  it 'keeps anonymous requests on the zero-token-read stock path', :aggregate_failures do
    expect(NativeApiAuth).not_to receive(:capture_request_token)
    expect_rejection(401, request_headers: {}, reads: [])
  end

  it 'uses only one token read for an unknown bearer', :aggregate_failures do
    expect_rejection(401, request_headers: { 'Authorization' => 'Bearer unknown-bookmark-token' })
    expect(auth_queries).to eq(%w(NativeApiAuthQueries::RequestToken))
  end

  it 'uses only one token read and no owner SELECT for an ownerless bearer', :aggregate_failures do
    token.update!(resource_owner_id: nil)
    expect_rejection(422)
    expect(auth_queries).to eq(%w(NativeApiAuthQueries::RequestToken))
    expect(@sql_events.map(&:name).uniq).to eq(['sql.qsql'])
  end

  it 'keeps scope, expiration and revocation denials ahead of reading bookmarks', :aggregate_failures do
    token.update!(scopes: 'read:follows')
    expect_rejection(403)
    token.update!(scopes: 'read:bookmarks', created_at: 2.days.ago, expires_in: 60)
    expect_rejection(401)
    token.update!(expires_in: nil, revoked_at: Time.current)
    expect_rejection(401)
  end

  it 'preserves the stock last-use effects for an admitted owner', :aggregate_failures do
    travel_to(Time.current.change(usec: 0)) do
      stale = 2.days.ago
      token.update_columns(last_used_at: stale, last_used_ip: nil)
      stock = read_page(stock: true)
      tracked = token.reload.attributes.values_at('last_used_at', 'last_used_ip')
      expect(tracked).not_to eq([stale, nil])
      token.update_columns(last_used_at: stale, last_used_ip: nil)

      expect(read_page).to eq(stock)
      expect(auth_queries).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner NativeApiAuthQueries::TrackLastUse))
      expect(token.reload.attributes.values_at('last_used_at', 'last_used_ip')).to eq(tracked)
    end
  end

  it 'sees a same-connection revocation that clears the cache before controller token lookup', :aggregate_failures do
    after_throttle { token.update_column(:revoked_at, Time.current) }
    stock = read_page(stock: true)
    expect(stock.first).to eq(401)
    expect(token_selects).to eq(%i(stock stock))
    token.update_column(:revoked_at, nil)

    expect(read_page).to eq(stock)
    expect(token_selects).to eq(%i(snapshot stock))
    expect(auth_queries).to eq(%w(NativeApiAuthQueries::RequestToken))
  end

  it 'holds the token already memoized by the controller across a same-connection revocation', :aggregate_failures do
    bookmark = Fabricate(:bookmark, account: viewer)
    allow(Api::V1::BookmarksController).to receive(:new).and_wrap_original do |build|
      build.call.tap do |controller|
        allow(controller).to receive(:require_not_suspended!).and_wrap_original do |check|
          check.call.tap do
            pool.with_connection(prevent_permanent_checkout: true) { token.update_column(:revoked_at, Time.current) }
          end
        end
      end
    end

    stock = read_page(stock: true)
    expect(stock.first).to eq(200)
    expect(response.parsed_body.pluck(:id)).to eq([bookmark.status_id.to_s])
    expect(token.reload.revoked_at).to be_present
    token.update_column(:revoked_at, nil)

    expect(read_page).to eq(stock)
    expect(token_selects).to eq([:snapshot])
    expect(token.reload.revoked_at).to be_present
    expect(read_page.first).to eq(401)
  end

  it 'looks up the owner at the controller boundary and sees a new suspension', :aggregate_failures do
    account_id = viewer.id
    suspended_at = Time.current
    after_throttle do
      Thread.new do
        pool.with_connection(prevent_permanent_checkout: true) do
          Account.where(id: account_id).update_all(suspended_at:)
        end
      end.value
    end

    stock = read_page(stock: true)
    expect(stock.first).to eq(403)
    viewer.reload.update_column(:suspended_at, nil)

    expect(NativeBookmarkPage).not_to receive(:load)
    expect(read_page).to eq(stock)
    expect(token_selects).to eq([:snapshot])
    expect(auth_queries).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner))
  end

  it 'retains the throttle token across a separate-connection revoke, but not on the next request', :aggregate_failures do
    token_id = token.id
    revoked_at = Time.current
    after_throttle do
      Thread.new do
        pool.with_connection(prevent_permanent_checkout: true) do
          Doorkeeper::AccessToken.where(id: token_id).update_all(revoked_at:)
        end
      end.value
    end

    stock = read_page(stock: true)
    expect(stock.first).to eq(200)
    expect(token_selects).to eq([:stock])
    expect(token.reload.revoked_at).to be_present
    token.update_column(:revoked_at, nil)

    expect(read_page).to eq(stock)
    expect(token_selects).to eq([:snapshot])
    expect(token.reload.revoked_at).to be_present
    expect(read_page.first).to eq(401)
  end
end
