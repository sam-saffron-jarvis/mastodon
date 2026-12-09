# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native account statuses' do
  include_context 'with API authentication', oauth_scopes: 'read:statuses'

  let(:account) { Fabricate(:account) }
  let(:path) { "/api/v1/accounts/#{account.id}/statuses" }

  def read_statuses(url, request_headers)
    events = []
    observer = ->(*args) { events << args.last.slice(:endpoint, :path, :reason) }
    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') { get url, headers: request_headers }

    [[response.status, response.body, response.headers.values_at('Link', 'ETag', 'Cache-Control')], events]
  end

  def expect_parity(query, request_headers: headers, route: :native, reason: :supported)
    url = "#{path}?#{query}"
    stock, stock_events = read_statuses(url, request_headers)
    native, native_events = read_statuses(url, request_headers.merge('X-Qsql-Native' => '1'))

    fallback, = read_statuses("#{url}&unused=1", request_headers)
    expect(fallback.first(2)).to eq(stock.first(2))
    expect(stock.first).to eq(200)
    expect(stock_events).to be_empty
    expect(native).to eq(stock)
    expect(native_events).to eq([{ endpoint: :account_statuses, path: route, reason: }])
    JSON.parse(stock[1]).pluck('id')
  end

  it 'includes self-replies and boosts, but not replies to others or direct posts in the profile' do
    original = Fabricate(:status, account:)
    self_reply = Fabricate(:status, account:, thread: original)
    other = Fabricate(:status)
    Fabricate(:status, account:, thread: other)
    boost = Fabricate(:status, account:, reblog: other)
    private_post = Fabricate(:status, account:, visibility: :private)
    direct_post = Fabricate(:status, account:, visibility: :direct)
    limited_post = Fabricate(:status, account:, visibility: :limited)
    [private_post, direct_post, limited_post].each { |status| Fabricate(:mention, account: user.account, status:) }

    expect(expect_parity('exclude_replies=true&exclude_direct=true')).to eq([private_post, boost, self_reply, original].map { |status| status.id.to_s })
    expect(expect_parity('exclude_replies=true&exclude_reblogs=false&exclude_direct=true')).to eq([private_post, boost, self_reply, original].map { |status| status.id.to_s })
    expect(expect_parity('exclude_replies=true&exclude_reblogs=true&exclude_direct=true')).to eq([private_post, self_reply, original].map { |status| status.id.to_s })
    expect(expect_parity('exclude_replies=true&exclude_direct=false')).to eq([limited_post, direct_post, private_post, boost, self_reply, original].map { |status| status.id.to_s })
    expect(expect_parity('exclude_replies=true&exclude_direct=true', request_headers: {})).to eq([boost, self_reply, original].map { |status| status.id.to_s })
  end

  context 'with an author or follower as viewer' do
    let(:account) { user.account }

    it 'keeps private posts but excludes direct and limited posts' do
      public_post = Fabricate(:status, account:)
      private_post = Fabricate(:status, account:, visibility: :private)
      direct_post = Fabricate(:status, account:, visibility: :direct)
      limited_post = Fabricate(:status, account:, visibility: :limited)
      follower = Fabricate(:user).account
      follower.follow!(account)
      [direct_post, limited_post].each { |status| Fabricate(:mention, account: follower, status:) }
      follower_token = Fabricate(:accessible_access_token, resource_owner_id: follower.user.id, scopes: 'read:statuses')

      expect(expect_parity('exclude_direct=true')).to eq([private_post.id.to_s, public_post.id.to_s])
      expect(expect_parity('exclude_direct=true', request_headers: { 'Authorization' => "Bearer #{follower_token.token}" })).to eq([private_post.id.to_s, public_post.id.to_s])
    end
  end

  it 'keeps the plain profile pin order but uses status IDs for upward pages and active status filters' do
    tag = Fabricate(:tag)
    first = Fabricate(:status, account:, tags: [tag], media_attachments: [Fabricate(:media_attachment, account:)])
    second = Fabricate(:status, account:, tags: [tag], thread: Fabricate(:status))
    third = Fabricate(:status, account:, tags: [tag], media_attachments: [Fabricate(:media_attachment, account:)])
    Fabricate(:status_pin, account:, status: first, created_at: 1.day.ago)
    Fabricate(:status_pin, account:, status: second, created_at: 3.days.ago)
    Fabricate(:status_pin, account:, status: third, created_at: 2.days.ago)
    query = 'exclude_direct=true&pinned=true'

    expect(expect_parity("#{query}&limit=2")).to eq([first.id.to_s, third.id.to_s])
    expect(expect_parity("#{query}&exclude_reblogs=false")).to eq([first.id.to_s, third.id.to_s, second.id.to_s])
    expect(expect_parity("#{query}&min_id=#{first.id}&limit=1")).to eq([second.id.to_s])
    expect(expect_parity("#{query}&tagged=#{tag.name.upcase}&limit=2")).to eq([third.id.to_s, second.id.to_s])
    expect(expect_parity("#{query}&exclude_replies=true")).to eq([third.id.to_s, first.id.to_s])
    expect(expect_parity("#{query}&exclude_reblogs=true")).to eq([third.id.to_s, second.id.to_s, first.id.to_s])
    expect(expect_parity("#{query}&only_media=true")).to eq([third.id.to_s, first.id.to_s])
  end

  it 'preserves cursor precedence, limits, and pagination links' do
    first, second, third, fourth = Fabricate.times(4, :status, account:)
    query = 'exclude_replies=true&exclude_direct=true&limit=1'

    expect(expect_parity("#{query}&max_id=#{fourth.id}&since_id=#{first.id}")).to eq([third.id.to_s])
    expect(expect_parity("#{query}&max_id=#{fourth.id}&min_id=#{first.id}&since_id=#{third.id}")).to eq([second.id.to_s])
    expect(expect_parity("#{query}&max_id=#{first.id}")).to be_empty
  end

  it 'combines attachment presence with the profile filters' do
    attachment = Fabricate(:media_attachment, account:)
    photo = Fabricate(:status, account:, media_attachments: [attachment], ordered_media_attachment_ids: [attachment.id])
    Fabricate(:status, account:)
    Fabricate(:status, account:, media_attachments: [Fabricate(:media_attachment, account:)], ordered_media_attachment_ids: [])
    Fabricate(:status, account:, thread: Fabricate(:status), media_attachments: [Fabricate(:media_attachment, account:)])

    expect(expect_parity('only_media=true&limit=40&exclude_replies=true&exclude_direct=true')).to eq([photo.id.to_s])
  end

  it 'keeps unknown, repeated, and structured parameters on stock' do
    Fabricate(:status, account:)

    expect_parity('offset=1', route: :fallback, reason: :unsupported_params)
    expect_parity('account_id=1', route: :fallback, reason: :unsupported_params)
    expect_parity('exclude_direct=true&%65xclude_direct=false', route: :fallback, reason: :ambiguous_params)
    expect_parity('exclude_direct[]=true', route: :fallback, reason: :unsupported_params)
    expect_parity('max_id=', route: :fallback, reason: :invalid_pagination)
  end

  it 'renders edited status, poll, media and quote payloads identically to the stock status scope' do
    media = Fabricate(:media_attachment, account:)
    status = Fabricate(:status, account:, edited_at: 1.hour.ago, media_attachments: [media], ordered_media_attachment_ids: [media.id])
    Fabricate(:quote, status:, state: :accepted)
    reply = Fabricate(:status, account:, thread: status)
    poll = Fabricate(:poll, account:, status: reply)
    reply.update!(poll:)

    typed, = read_statuses(path, headers)
    fallback, = read_statuses("#{path}?unused=1", headers)

    expect(typed).to eq(fallback)
    expect(JSON.parse(typed[1]).pluck('id')).to include(status.id.to_s)
  end

  context 'with media and poll render reads' do
    let(:media_owner) { Fabricate(:account, suspended: true) }
    let(:media) { Fabricate(:media_attachment, account: media_owner) }
    let!(:photo) { Fabricate(:status, account:, media_attachments: [media], ordered_media_attachment_ids: [media.id]) }
    let(:poll_owner) { Fabricate(:remote_account, domain: 'account-status-poll.example') }
    let!(:poll) do
      status = Fabricate(:status, account:)
      Fabricate(:poll, status:, account: poll_owner, options: ['First :account_status_poll:', 'Second']).tap do |record|
        status.update_column(:poll_id, record.id)
      end
    end

    it 'hydrates the media and reads the actual poll owner, emoji misses and fresh viewer votes during rendering', :aggregate_failures do
      emoji = Fabricate(:custom_emoji, domain: poll_owner.domain, shortcode: 'account_status_poll', visible_in_picker: false)
      local_emoji = Fabricate(:custom_emoji, shortcode: 'account_status_author')
      account.update!(display_name: "Author :#{local_emoji.shortcode}:")
      [emoji, local_emoji].each { |item| Rails.cache.delete(EntityCache.instance.to_key(:emoji, item.shortcode, item.domain)) }
      Fabricate(:poll_vote, poll:, choice: 0)
      url = "#{path}?limit=2"
      request_headers = headers
      typed = nil

      events = capture_notifications(/\Asql\.(?:active_record|qsql(?:\.entity_cache)?)\z/) do
        typed, = read_statuses(url, request_headers)
      end
      payload = response.parsed_body.index_by { |status| status[:id] }
      expect(response).to have_http_status(200)
      expect(typed[2].first).to be_present
      expect(payload.dig(photo.id.to_s, :media_attachments, 0, :url)).to eq(REST::MediaAttachmentSerializer.new(media).media_proxy_url(media.id, :original))
      expect(payload.dig(poll.status_id.to_s, :poll)).to include(voted: false, own_votes: [], emojis: [include(shortcode: emoji.shortcode, visible_in_picker: false)])
      expect(payload.dig(poll.status_id.to_s, :account, :emojis)).to include(include(shortcode: local_emoji.shortcode))
      expect(events.map { |event| event.payload[:name] }).to_not include('Status Load')
      labels = events.filter_map { |event| event.payload[:label] }
      expect(labels.grep(/PollOwner|PollVoteQueries::(?:Voted|Choices)|EntityCacheQueries::Emojis\[remote\]/))
        .to contain_exactly('NativeNotificationQueries::PollOwner', 'PollVoteQueries::Voted', 'PollVoteQueries::Choices', 'EntityCacheQueries::Emojis[remote]')
      expect(labels).to include('EntityCacheQueries::Emojis[local]')
      expect(read_statuses("#{url}&unused=1", headers).first).to eq(typed)

      Fabricate(:poll_vote, poll:, account: user.account, choice: 1)
      read_statuses(url, headers)
      expect(response.parsed_body.first[:poll]).to include(voted: true, own_votes: [1])
    end

    it 'does not add viewer attributes or read ballots for an anonymous typed page' do
      events = capture_notifications('sql.qsql') { read_statuses(path, {}) }

      expect(response).to have_http_status(200)
      payload = response.parsed_body.first[:poll]
      expect(payload).to_not have_key(:voted)
      expect(payload).to_not have_key(:own_votes)
      expect(events.filter_map { |event| event.payload[:label] }).to_not include('PollVoteQueries::Voted', 'PollVoteQueries::Choices')
    end

    it 'skips media and poll queries for an empty typed page' do
      events = capture_notifications('sql.qsql') do
        read_statuses("#{path}?max_id=#{photo.id}", headers)
      end

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to eq([])
      expect(events.filter_map { |event| event.payload[:label] }).to_not include('HomeStatusPageQueries::Payloads', 'NativeNotificationQueries::PollOwner', 'PollVoteQueries::Voted', 'PollVoteQueries::Choices')
    end

    context 'outside the ordinary typed renderer' do
      before do
        allow(HomeStatusPage).to receive(:preload).and_call_original
        allow(GroupedNotificationPollReads).to receive(:with).and_call_original
      end

      def expect_no_typed_render_reads
        expect(HomeStatusPage).to_not have_received(:preload).with(anything, render_media: true)
        expect(GroupedNotificationPollReads).to_not have_received(:with)
      end

      it 'leaves unsupported requests on the stock scope' do
        read_statuses("#{path}?unused=1", headers)

        expect(response).to have_http_status(200)
        expect(response.parsed_body.first[:poll][:id]).to eq(poll.id.to_s)
        expect_no_typed_render_reads
      end

      it 'leaves the opt-in native renderer alone' do
        _, events = read_statuses(path, headers.merge('X-Qsql-Native' => '1'))

        expect(response).to have_http_status(200)
        expect(events).to eq([{ endpoint: :account_statuses, path: :native, reason: :supported }])
        expect_no_typed_render_reads
      end

      it 'does not activate render reads when the opt-in renderer declines a typed page' do
        Fabricate(:tagged_object, status: photo, object: Fabricate(:collection, account:))

        _, events = read_statuses(path, headers.merge('X-Qsql-Native' => '1'))

        expect(response).to have_http_status(200)
        expect(events).to eq([{ endpoint: :account_statuses, path: :fallback, reason: :unsupported_status_page }])
        expect(response.parsed_body.first[:poll][:id]).to eq(poll.id.to_s)
        expect_no_typed_render_reads
      end

      it 'does not activate render reads on the opt-in auth path' do
        read_statuses(path, headers.merge('X-Qsql-Native-Auth' => '1'))

        expect(response).to have_http_status(200)
        expect(response.parsed_body.first[:poll][:id]).to eq(poll.id.to_s)
        expect_no_typed_render_reads
      end

      it 'keeps the existing rendering behavior with a replica configured' do
        ClimateControl.modify(REPLICA_DB_NAME: 'configured') { read_statuses(path, headers) }

        expect(response).to have_http_status(200)
        expect(response.parsed_body.first[:poll][:id]).to eq(poll.id.to_s)
        expect_no_typed_render_reads
      end
    end
  end

  it 'preserves the account not-found response' do
    url = '/api/v1/accounts/0/statuses?exclude_replies=true&exclude_direct=true'
    stock, stock_events = read_statuses(url, headers)
    native, native_events = read_statuses(url, headers.merge('X-Qsql-Native' => '1'))

    expect(stock.first).to eq(404)
    expect(stock_events).to be_empty
    expect(native).to eq(stock)
    expect(native_events).to eq([{ endpoint: :account_statuses, path: :native, reason: :missing_account }])
  end

  it 'keeps request shapes that cannot be rendered natively on stock' do
    status = Fabricate(:status, account:)
    Fabricate(:tagged_object, status:, object: Fabricate(:collection, account:))

    expect(expect_parity('exclude_replies=true&exclude_direct=true', route: :fallback, reason: :unsupported_status_page)).to eq([status.id.to_s])
  end
end
