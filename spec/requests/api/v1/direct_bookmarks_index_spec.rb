# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Bookmarked status page and bearer boundaries', :clean_committed_records, use_transactional_tests: false do
  let(:path) { '/api/v1/bookmarks' }
  let(:user) { Fabricate(:user, current_sign_in_at: Time.current) }
  let(:viewer) { user.account }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:bookmarks', last_used_at: Time.current) }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  it 'loads the kept private and direct bookmarks with their actual status flags', :aggregate_failures do
    remote = Fabricate(:remote_account, silenced: true)
    private_status = Fabricate(:status, account: remote, visibility: :private, text: '<p>Still bookmarked.</p>')
    direct_status = Fabricate(:status, account: viewer, visibility: :direct, text: 'A direct post & details')
    viewer.mute!(remote)
    Fabricate(:favourite, account: viewer, status: private_status)
    first_bookmark = Fabricate(:bookmark, account: viewer, status: direct_status)
    last_bookmark = Fabricate(:bookmark, account: viewer, status: private_status)
    Fabricate(:bookmark, account: viewer).status.discard!
    Fabricate(:bookmark)

    labels = read_page

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck('id', 'visibility', 'bookmarked', 'favourited')).to eq([
      [private_status.id.to_s, 'private', true, true],
      [direct_status.id.to_s, 'direct', true, false],
    ])
    expect(response).to include_pagination_headers(prev: api_v1_bookmarks_url(min_id: last_bookmark.id))
    expect(response.headers['Link']).not_to include("max_id=#{first_bookmark.id}")
    expect(page_reads(labels)).to contain_exactly('Bookmarks::Queries::PageDown')
    expect(labels).not_to include('StatusGraphQueries::FindStatus')
  end

  it 'loads visible quote bodies and viewer flags in bounded batches', :aggregate_failures do
    first, second = Fabricate.times(2, :quote, state: :accepted)
    [first, second].each { |quote| Fabricate(:bookmark, account: viewer, status: quote.status) }
    Fabricate(:favourite, account: viewer, status: first.quoted_status)
    labels = read_page

    expect(response.parsed_body.map { |entry| entry.dig('quote', 'quoted_status') }).to match([
      include('id' => second.quoted_status_id.to_s, 'favourited' => false),
      include('id' => first.quoted_status_id.to_s, 'favourited' => true),
    ])
    expect(labels.count('HomeStatusPageQueries::Payloads')).to eq(2)
    expect(labels.count('NativeTimelineRelationshipQueries::StatusFlags')).to eq(1)
    expect(labels).not_to include('StatusGraphQueries::StatusStatForStatus')
  end

  it 'renders a reply from its page row without loading the parent or building mutable records' do
    parent = Fabricate(:status)
    reply = Fabricate(:status, thread: parent, text: 'My own saved reply')
    Fabricate(:bookmark, account: viewer, status: reply)
    headers
    allow(Status).to receive(:instantiate).and_call_original
    allow(BookmarkEntry).to receive(:new).and_call_original

    labels = read_page

    expect(response.parsed_body.sole).to include('id' => reply.id.to_s, 'in_reply_to_id' => parent.id.to_s, 'bookmarked' => true)
    expect(labels).not_to include('HomeStatusPageQueries::Related')
    expect(Status).not_to have_received(:instantiate)
    expect(BookmarkEntry).not_to have_received(:new)
  end

  it 'does not expose a quoted status to a blocked viewer through their own bookmark' do
    quote = Fabricate(:quote, state: :accepted)
    Fabricate(:bookmark, account: viewer, status: quote.status)
    quote.quoted_status.account.block!(viewer)

    labels = read_page

    expect(response.parsed_body.sole.fetch('quote')).to eq('state' => 'unauthorized', 'quoted_status' => nil)
    expect(labels.count('HomeStatusPageQueries::Payloads')).to eq(1)
  end

  it 'returns an empty page without a Link header' do
    read_page

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq([])
    expect(response.headers['Link']).to be_nil
  end

  it 'paginates a full page using bookmark IDs and exclusive bounds', :aggregate_failures do
    older, *bookmarks = Fabricate.times(21, :bookmark, account: viewer)
    labels = read_page
    expect(labels.count('HomeStatusPageQueries::Payloads')).to eq(1)
    expect(labels.count('NativeTimelineAccountQueries::PageAuthors')).to eq(1)
    expect(labels).not_to include('HomeStatusPageQueries::Authors')
    expect(labels).not_to include('StatusGraphQueries::StatusStatForStatus')
    expect(response.parsed_body.pluck('id')).to eq(bookmarks.reverse.map { |bookmark| bookmark.status_id.to_s })
    expect(response).to include_pagination_headers(next: api_v1_bookmarks_url(max_id: bookmarks.first.id), prev: api_v1_bookmarks_url(min_id: bookmarks.last.id))

    read_page("#{path}?max_id=#{bookmarks.first.id}")
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck('id')).to eq([older.status_id.to_s])
    read_page("#{path}?min_id=#{bookmarks.last.id}")
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq([])
  end

  it 'renders tagged collections and a legacy raw boost with normal bookmark flags', :aggregate_failures do
    status = Fabricate(:status, account: viewer)
    collection = Fabricate(:collection, account: viewer)
    Fabricate(:tagged_object, status:, object: collection)
    Fabricate(:bookmark, account: viewer, status:)
    original = Fabricate(:status)
    boost = Fabricate(:status, reblog: original)
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      Bookmarks::Queries::Insert.call(db, account_id: viewer.id, status_id: boost.id, now: Time.current.floor(6))
    end

    read_page

    expect(response.parsed_body).to match([
      include('id' => boost.id.to_s, 'reblog' => include('id' => original.id.to_s, 'bookmarked' => false)),
      include('id' => status.id.to_s, 'tagged_collections' => [include('id' => collection.id.to_s)]),
    ])
  end

  it 'keeps anonymous, invalid, ownerless, wrong-scope, expired and revoked credentials outside the page read', :aggregate_failures do
    Fabricate(:bookmark, account: viewer)
    expect_rejection(401, request_headers: {})
    expect_rejection(401, request_headers: { 'Authorization' => 'Bearer no-such-bookmarks-token' })
    client = Fabricate(:client_credentials_token, scopes: 'read:bookmarks')
    expect_rejection(422, request_headers: { 'Authorization' => "Bearer #{client.token}" })
    token.update!(scopes: 'read:follows')
    expect_rejection(403)
    token.update!(scopes: 'read:bookmarks', created_at: 2.days.ago, expires_in: 60)
    expect_rejection(401)
    token.update!(expires_in: nil, revoked_at: Time.current)
    expect_rejection(401)
  end

  it 'records last use for an admitted owner' do
    freeze_time do
      token.update_columns(last_used_at: 2.days.ago, last_used_ip: nil)

      read_page(request_headers: headers.merge('REMOTE_ADDR' => '192.0.2.10'))

      expect(response).to have_http_status(:ok)
      expect(token.reload).to have_attributes(last_used_at: Time.current, last_used_ip: IPAddr.new('192.0.2.10'))
    end
  end

  it 'rejects token revocation after throttle classification, before the controller reads the page', :aggregate_failures do
    Fabricate(:bookmark, account: viewer)
    after_throttle { token.update_column(:revoked_at, Time.current) }

    expect_rejection(401)
    expect(token.reload.revoked_at).to be_present
  end

  it 'sees a suspension committed before the controller reads the owner', :aggregate_failures do
    Fabricate(:bookmark, account: viewer)
    after_throttle do
      on_separate_database_connection(ApplicationRecord) { viewer.update_column(:suspended_at, Time.current) }
    end

    expect_rejection(403)
    expect(viewer.reload).to be_suspended
  end

  it 'rejects revocation on a separate committed connection before controller token lookup', :aggregate_failures do
    Fabricate(:bookmark, account: viewer)
    after_throttle do
      on_separate_database_connection(ApplicationRecord) { token.update_column(:revoked_at, Time.current) }
    end

    expect_rejection(401)
    expect(token.reload.revoked_at).to be_present
    expect_rejection(401)
  end

  private

  def read_page(request_path = path, request_headers: headers)
    capture_notifications('sql.qsql') do
      get request_path, headers: { 'Accept' => 'application/json' }.merge(request_headers)
    end.filter_map { |event| event.payload[:label] }
  end

  def page_reads(labels)
    labels.grep(/\ABookmarks::Queries::Page/)
  end

  def expect_rejection(status, **)
    labels = read_page(**)
    expect(response).to have_http_status(status)
    expect(page_reads(labels)).to be_empty
  end

  def after_throttle(&mutation)
    bucket = "throttle_per_token_api:#{token.id}"
    pending = true
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
      count.call(key, period).tap do
        next unless key == bucket && pending

        pending = false
        mutation.call
      end
    end
  end
end
