# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native Home timeline' do
  let(:viewer) { Fabricate(:user).account }
  let(:author) { Fabricate(:account) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: viewer.user.id, scopes: 'read:statuses') }
  let(:feed_key) { FeedManager.instance.key(:home, viewer.id) }

  def home_response(params, native: false, pipeline: nil)
    headers = { 'Authorization' => "Bearer #{token.token}" }
    headers['X-Qsql-Native'] = '1' if native
    headers['X-Qsql-Pipeline'] = pipeline if pipeline
    events = []
    observer = ->(*args) { events << args.last }
    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') do
      get '/api/v1/timelines/home', headers:, params:
    end
    [response.status, response.body, response.headers['Link'], response.headers['Mastodon-Async-Refresh'], events]
  end

  def expect_home(ids, params: {}, status: 200, async_refresh: nil)
    stock = home_response(params)
    expect(stock).to match([status, a_kind_of(String), ids.empty? ? nil : a_kind_of(String), async_refresh, []])
    expect(JSON.parse(stock[1]).pluck('id')).to eq(ids.map(&:to_s))
    [nil, '0', 'max'].each do |pipeline|
      expect(home_response(params, native: true, pipeline:)).to eq(stock.first(4) + [[{ endpoint: :home, path: :native, reason: :supported }]])
    end
  end

  def expect_fallback(params: {}, reason:, pipeline: nil)
    stock = home_response(params)
    expect(stock.last).to be_empty
    expect(home_response(params, native: true, pipeline:)).to eq(stock.first(4) + [[{ endpoint: :home, path: :fallback, reason: }]])
  end

  it 'renders the ordinary page from rows, without loading reply parents or writable posts', :aggregate_failures do
    parent = Fabricate(:status)
    post = Fabricate(:status, account: author, thread: parent, text: 'Here is the answer')
    tag = Fabricate(:tag, name: 'projection')
    post.add_tag(tag)
    target = Fabricate(:account)
    Fabricate(:mention, status: post, account: target)
    Fabricate(:mention, status: post, silent: true)
    redis.zadd(feed_key, post.id, post.id)
    token

    [Status, StatusStat, Mention, Tag, Conversation].each { |model| expect(model).not_to receive(:instantiate) }
    queries = capture_notifications('sql.qsql') { home_response({}) }

    expect(response).to have_http_status(:ok)
    expect(queries.map { |event| event.payload[:label] }).not_to include('HomeStatusPageQueries::Related')
    expect(response.parsed_body.sole).to include(id: post.id.to_s, in_reply_to_id: parent.id.to_s,
                                                mentions: [include(id: target.id.to_s)], tags: [include(name: 'projection')])
  end

  it 'preserves the REST tag normalization even for legacy rows' do
    name = 'MiXeDÉ'
    payload = Struct.new(:mentions, :quote, :poll, :attachments, :card, :tags).new(tags: [{ 'name' => name }])
    post = TimelinePost.new(Fabricate(:status), payload, {}, render_media: false)
    expect(post.tags.sole.name).to eq(Tag.instantiate('name' => name).name)
  end

  it 'reads a repeated author’s move destination only once per page' do
    destination = Fabricate(:account)
    author.update!(moved_to_account: destination)
    posts = Fabricate.times(2, :status, account: author)
    redis.zadd(feed_key, posts.map { |post| [post.id, post.id] })
    allow(Account).to receive(:find_by).and_call_original

    home_response({})

    expect(response.parsed_body.map { |post| post.dig('account', 'moved', 'id') }).to eq([destination.id.to_s] * 2)
    expect(Account).to have_received(:find_by).with(id: destination.id).once
  end

  it 'denies a nested quote when its own author blocks the viewer' do
    inner = Fabricate(:status)
    inner.account.block!(viewer)
    middle = Fabricate(:status)
    outer = Fabricate(:status, account: author)
    Fabricate(:quote, status: middle, quoted_status: inner, state: :accepted)
    Fabricate(:quote, status: outer, quoted_status: middle, state: :accepted)
    redis.zadd(feed_key, outer.id, outer.id)

    expect_home([outer.id])
    expect(response.parsed_body.sole.dig('quote', 'quoted_status', 'quote')).to eq('state' => 'unauthorized', 'quoted_status_id' => nil)
  end

  it 'filters a projected post only once when it also appears as a quote target' do
    inner = Fabricate(:status)
    outer = Fabricate(:status, account: author)
    Fabricate(:quote, status: outer, quoted_status: inner, state: :accepted)
    redis.zadd(feed_key, [inner, outer].map { |entry| [entry.id, entry.id] })
    seen = []
    allow(FilterCache).to receive(:apply).and_wrap_original do |apply, filters, status|
      seen << status.id
      apply.call(filters, status)
    end

    home_response({})
    expect(seen).to eq([outer.id, inner.id])
  end

  it 'renders a linked preview with the original URL, sanitized embed and author without a card model' do
    post = Fabricate(:status, account: author)
    card = Fabricate(:preview_card, author_account: author, unverified_author_account_id: viewer.id,
                                   published_at: 1.day.ago, html: '<script>alert(1)</script>hello')
    link = PreviewCardsStatus.attach!(status: post, preview_card: card, url: 'https://preview.example/original')
    redis.zadd(feed_key, post.id, post.id)
    card.original_url = link.url
    expected = serialized_record_json(card, REST::PreviewCardSerializer, options: { scope: viewer.user, scope_name: :current_user })
    expect(PreviewCard).not_to receive(:instantiate)

    expect_home([post.id])
    expect(response.parsed_body.sole.fetch('card')).to eq(expected)
  end

  it 'checks the kept bit from the payload even if a selected post was just discarded' do
    post = Fabricate(:status, account: author)
    media = Fabricate(:media_attachment, status: post, account: author)
    redis.zadd(feed_key, post.id, post.id)
    allow(HomeStatusPageQueries::Payloads).to receive(:call).and_wrap_original do |query, db, **binds|
      StatusFixture.write_row(post, deleted_at: Time.current)
      query.call(db, **binds)
    end

    home_response({})

    expect(response.parsed_body.sole[:media_attachments].sole[:url]).to eq(media_proxy_url(media.id, :original))
  end

  context 'with interleaved visible, excluded and sparse entries', :aggregate_failures do
    def post_at(second, account: author, **attributes)
      Fabricate(:status, account:, created_at: Time.utc(2026, 1, 1, 0, 0, second), **attributes)
    end

    let(:oldest) { post_at(1, account: viewer) }
    let(:reply) { post_at(2, thread: oldest) }
    let(:boost) { post_at(3, reblog: oldest) }
    let(:older_direct) { post_at(4, visibility: :direct) }
    let(:middle) { post_at(5) }
    let(:quote) { post_at(6) }
    let(:newest) { post_at(7) }
    let(:direct) { post_at(8, visibility: :direct) }
    let(:deleted) { post_at(9) }
    let(:stale_id) { deleted.id + 1024 }

    before do
      entries = [oldest, reply, boost, older_direct, middle, quote, newest, direct, deleted]
      Fabricate(:quote, status: quote, quoted_status: oldest, legacy: true)
      deleted.discard!
      redis.zadd(feed_key, (entries.map(&:id) + [stale_id]).map { |id| [id, id] })
    end

    it 'loads the first SPA page and keeps both cursor links with exclude_direct' do
      expect_home([newest.id, quote.id, middle.id, boost.id, reply.id, oldest.id], params: { exclude_direct: true })
      expect_home([newest.id, quote.id], params: { exclude_direct: true, limit: 2 })
      expect(response).to include_pagination_headers(
        next: api_v1_timelines_home_url(exclude_direct: true, limit: 2, max_id: quote.id),
        prev: api_v1_timelines_home_url(exclude_direct: true, limit: 2, min_id: newest.id)
      )
    end

    it 'uses exclusive SPA paging and refresh boundaries' do
      expect_home([quote.id, middle.id, boost.id], params: { exclude_direct: true, max_id: newest.id, limit: 3 })
      expect_home([newest.id], params: { exclude_direct: true, since_id: quote.id })
      expect_home([newest.id], params: { exclude_direct: true, since_id: quote.id, max_id: direct.id })
    end

    it 'uses stock truthiness, quote association presence, and reply filtering' do
      expect_home([newest.id], params: { exclude_direct: 'false', limit: 1 })
      expect_home([newest.id], params: { exclude_direct: '', limit: 1 })
      expect_home([middle.id, oldest.id], params: { exclude_direct: true, exclude_reblogs: true, exclude_quotes: true, exclude_replies: true, max_id: newest.id })
    end

    it 'selects the oldest filtered min_id page, ignores since_id, and returns descending IDs' do
      filters = { exclude_direct: true, exclude_reblogs: true, exclude_quotes: true, exclude_replies: true }
      expect_home([newest.id, middle.id], params: filters.merge(min_id: oldest.id, since_id: direct.id, limit: 2))
      expect_home([middle.id], params: filters.merge(min_id: oldest.id, max_id: newest.id, limit: 1))
      expect_home([boost.id, reply.id], params: { min_id: oldest.id, since_id: direct.id, limit: 2 })
    end

    it 'does not backfill an unfiltered sparse Redis window or emit links for an empty page' do
      expect_home([direct.id], params: { limit: 3 })
      expect_home([], params: { limit: 1 })
      expect_home([], params: { exclude_direct: true, limit: 0 })
    end

    it 'returns the partial-content status, async result count, and links during regeneration' do
      refresh = AsyncRefresh.create("account:#{viewer.id}:regeneration", count_results: true)
      refresh.increment_result_count(by: 3)
      async_header = "id=\"#{refresh.id}\", retry=5, result_count=3"

      expect_home([newest.id], params: { exclude_direct: true, limit: 1 }, status: 206, async_refresh: async_header)
      expect_home([], params: { exclude_direct: true, since_id: direct.id }, status: 206, async_refresh: async_header)
    end

    it 'keeps unported request shapes on stock' do
      expect_fallback(params: { source: true }, reason: :unsupported_params)
      expect_fallback(params: { exclude_direct: ['true'] }, reason: :unsupported_params)
    end
  end

  context 'with a boosted quote and a cross-domain poll' do
    let(:remote) { Fabricate(:remote_account) }
    let!(:local_emoji) { Fabricate(:custom_emoji, shortcode: 'party') }
    let!(:remote_emoji) { Fabricate(:custom_emoji, shortcode: 'party', domain: remote.domain) }
    let(:target) { Fabricate(:status, account: author) }
    let(:quoted) { Fabricate(:status, account: viewer) }
    let(:status) { Fabricate(:status, account: author, text: "Hi @#{viewer.username}") }
    let(:boost) { Fabricate(:status, account: viewer, reblog: status) }

    before do
      author.update!(note: "Hello @#{viewer.username}", fields: [{ name: 'Mood', value: ' :party: ' }])
      Fabricate(:quote, status: quoted, quoted_status: target, state: :accepted)
      Fabricate(:status_pin, status: quoted, account: viewer)
      poll = Fabricate(:poll, status: quoted, account: remote, options: [':party:', 'Other'])
      quoted.poll_id = poll.id
      Posting::Revision.commit!(quoted)
      Fabricate(:mention, status:, account: viewer)
      Fabricate(:quote, status:, quoted_status: quoted, state: :accepted)
      redis.zadd(feed_key, [status, boost].map { |entry| [entry.id, entry.id] })
    end

    it 'keeps status and poll emoji domains, profile fields, mentions, and nested quotes in parity', :aggregate_failures do
      expect_home([boost.id, status.id])

      payload = response.parsed_body.last
      expect(payload['mentions'].pluck('id')).to eq([viewer.id.to_s])
      expect(payload['content']).to include('class="u-url mention"')
      expect(payload['account']['note']).to include('class="u-url mention"')
      expect(payload['account']['fields']).to contain_exactly(include('name' => 'Mood', 'value' => ':party:'))
      expect(payload['account']['emojis'].pluck('url')).to contain_exactly(end_with(local_emoji.image.url))
      nested = payload.dig('quote', 'quoted_status')
      expect(nested).to include('pinned' => true, 'quote' => { 'state' => 'accepted', 'quoted_status_id' => target.id.to_s })
      expect(nested['emojis'].pluck('url')).to contain_exactly(end_with(local_emoji.image.url))
      expect(nested.dig('poll', 'emojis').pluck('url')).to contain_exactly(end_with(remote_emoji.image.url))
    end
  end

  it 'falls back to stock when profile input changes between max pipeline flights' do
    status = Fabricate(:status, account: author)
    redis.zadd(feed_key, status.id, status.id)
    allow(NativeTimeline::Accounts).to receive(:enqueue_rows).and_wrap_original do |call, *args|
      author.update!(note: 'Edited after the graph read')
      call.call(*args)
    end

    native = home_response({}, native: true, pipeline: 'max')
    stock = home_response({})

    expect(native).to eq(stock.first(4) + [[{ endpoint: :home, path: :fallback, reason: :unsupported_load }]])
    expect(stock[1]).to include('Edited after the graph read')
  end

  it 'renders an empty partial page once without a decision subscriber', :aggregate_failures do
    refresh = AsyncRefresh.create("account:#{viewer.id}:regeneration")
    headers = { 'Authorization' => "Bearer #{token.token}", 'X-Qsql-Native' => '1' }

    get '/api/v1/timelines/home', headers:, params: { exclude_direct: true }

    expect(response).to have_http_status(:partial_content).and not_have_http_link_header
    expect(response.parsed_body).to eq([])
    expect(response.headers['Mastodon-Async-Refresh']).to eq("id=\"#{refresh.id}\", retry=5")
  end

  it 'reports a real load bailout without changing the stock response' do
    status = Fabricate(:status, account: viewer)
    collection = Fabricate(:collection, account: viewer)
    Fabricate(:tagged_object, status:, object: collection)
    redis.zadd(feed_key, status.id, status.id)

    expect_fallback(reason: :unsupported_load)
    expect_fallback(reason: :unsupported_load, pipeline: 'max')
  end

  it 'falls through to stock when the loaded page cannot be rendered' do
    status = Fabricate(:status, account: viewer)
    redis.zadd(feed_key, status.id, status.id)
    timeline = instance_double(NativeTimeline::Home, load: true, json: nil)
    allow(NativeTimeline::Home).to receive(:new).and_return(timeline)

    expect_fallback(reason: :unsupported_render)
  end
end
