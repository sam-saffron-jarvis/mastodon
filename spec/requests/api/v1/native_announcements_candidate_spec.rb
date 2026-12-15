# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Direct browser announcements index', :clean_committed_records, use_transactional_tests: false do
  let(:path) { '/api/v1/announcements' }
  let(:user) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read', last_used_at: Time.current) }
  let(:token_read) { 'NativeApiAuthQueries::RequestToken' }
  let(:owner_read) { 'NativeApiAuthQueries::StatusCreateOwner' }
  let(:list_read) { 'NativeAnnouncementQueries::DirectPublished' }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    allow(NativeApiAuth).to receive(:announcements_request?).and_wrap_original do |predicate, request|
      !@force_stock && predicate.call(request)
    end
  end

  it 'keeps the stock painter, mute and reaction reads in order for each announcement', :aggregate_failures do
    public_status = Fabricate(:status)
    private_status = Fabricate(:status, visibility: :private)
    earlier = Fabricate(:announcement, text: 'Cat news #Caturday', starts_at: 3.days.ago, ends_at: 2.days.ago, status_ids: [public_status.id, private_status.id])
    later = Fabricate(:announcement, text: 'Dog news & https://example.org/dogs')
    Fabricate(:announcement, published: false, scheduled_at: 1.day.from_now)
    Fabricate(:announcement_mute, announcement: earlier, account: user.account)
    emoji = Fabricate(:custom_emoji)
    Fabricate(:announcement_reaction, announcement: earlier, account: user.account, name: emoji.shortcode, created_at: 1.hour.ago)
    Fabricate(:announcement_reaction, announcement: earlier, account: Fabricate(:account), name: '👍')
    observe_painter(earlier.text, later.text)

    stock = read_announcements(candidate: false)
    stock_order = painter_order
    expect(stock.first).to eq(200)
    expect(stock[1]).to match([
      a_hash_including(id: earlier.id.to_s, read: true, statuses: [include(id: public_status.id.to_s)], tags: [include(name: 'caturday')],
                       reactions: [include(name: emoji.shortcode, me: true, url: a_kind_of(String)), include(name: '👍', me: false)]),
      a_hash_including(id: later.id.to_s, read: false, content: a_string_including('href="https://example.org/dogs"'), reactions: []),
    ])
    expect(stock_order.tally).to eq(earlier.text => 1, later.text => 1, mute: 2, reaction: 2)

    expect(read_announcements).to eq(stock)
    expect(candidate_reads).to eq([token_read, owner_read, list_read])
    expect(token_selects).to eq([:typed])
    expect(painter_order).to eq(stock_order)
  end

  it 'moves only the two stock serializer reads to the direct pool, in painter order', :aggregate_failures do
    earlier = Fabricate(:announcement, text: 'Cat news', starts_at: 3.days.ago, ends_at: 2.days.ago, status_ids: nil)
    later = Fabricate(:announcement, text: 'Dog news & https://example.org/dogs', status_ids: [])
    Fabricate(:announcement_mute, announcement: earlier, account: user.account)
    Fabricate(:announcement_reaction, announcement: earlier, account: user.account, name: '👍')
    observe_painter(earlier.text, later.text)
    allow(NativeAnnouncements).to receive(:load_direct).and_wrap_original do |load|
      load.call.tap { |announcements| @loaded_status_ids = announcements&.map(&:status_ids) }
    end

    stock = read_with_serializer_trace(candidate: false)
    order = painter_order
    expect(stock.first).to eq(200)
    expect(stock[1]).to match([include(read: true, statuses: [], reactions: [include(name: '👍', count: 1, me: true)]), include(read: false, statuses: [], reactions: [])])
    expect(order.tally).to eq(earlier.text => 1, later.text => 1, mute: 2, reaction: 2)
    expect(@serializer_sources).to eq([:rails] * 4)

    expect(read_with_serializer_trace).to eq(stock)
    expect(@loaded_status_ids).to eq([nil, []])
    expect(candidate_reads).to eq([token_read, owner_read, list_read])
    expect(painter_order).to eq(order)
    expect(@serializer_sources).to eq([:direct] * 4)
  end

  it 'rechecks the Rails query cache between the actual serializer reads', :aggregate_failures do
    announcement = Fabricate(:announcement, text: 'Server news', status_ids: nil)
    observe_painter(announcement.text)
    stock = read_with_serializer_trace(candidate: false)
    order = painter_order
    pool = ApplicationRecord.connection_pool
    primed = false
    # AMS can visit reactions while discovering collection cache keys, before
    # rendering attributes. Prime once, after whichever read actually ran first.
    allow(NativeAnnouncements::SerializerSource).to receive(:with).and_wrap_original do |source, **options, &query|
      source.call(**options, &query).tap do
        next if primed

        primed = true
        expect(pool.active_connection?).to be_falsey
        expect(pool.query_cache).to be_empty
        ApplicationRecord.with_connection(prevent_permanent_checkout: true) do |connection|
          connection.select_value("SELECT id FROM announcements WHERE id = #{Integer(announcement.id)}")
        end
        expect(pool.active_connection?).to be_falsey
        expect(pool.query_cache).not_to be_empty
      end
    end

    expect(read_with_serializer_trace).to eq(stock)
    expect(primed).to be(true)
    expect(painter_order).to eq(order)
    expect(@serializer_sources).to eq(%i(direct rails))
  end

  it 'does not read reactions when disabled on the direct path', :aggregate_failures do
    allow(Rails.configuration.x.mastodon).to receive(:disable_announcement_reactions).and_return(true)
    Fabricate(:announcement, text: 'Server news')

    stock = read_with_serializer_trace(candidate: false)
    expect(stock[1].sole).to include(reactions_allowed: false, reactions: [])
    expect(read_with_serializer_trace).to eq(stock)
    expect(painter_order).to eq([:mute])
    expect(@serializer_sources).to eq([:direct])
  end

  it 'uses one shared token read but no owner or list read for unknown and ownerless tokens', :aggregate_failures do
    ownerless = Fabricate(:accessible_access_token, resource_owner_id: nil, scopes: 'read', last_used_at: Time.current)
    ['unknown-announcement-credential', ownerless.token].each do |credential|
      { nil => 422, 'true' => 401 }.each do |restriction, status|
        ClimateControl.modify DISALLOW_UNAUTHENTICATED_API_ACCESS: restriction do
          stock = read_announcements(candidate: false, credential:)
          expect(stock.first).to eq(status)
          expect(token_selects).to eq(%i(database cached))
          expect(read_announcements(credential:)).to eq(stock)
          expect(candidate_reads).to eq([token_read])
          expect(token_selects).to eq([:typed])
        end
      end
    end
  end

  it 'does not validate scope, expiry or revocation on index', :aggregate_failures do
    announcement = Fabricate(:announcement)
    token.update_columns(scopes: 'write:statuses', created_at: 1.day.ago, expires_in: 60, revoked_at: 1.hour.ago)

    stock = read_announcements(candidate: false)
    expect(stock.first).to eq(200)
    expect(stock[1].pluck(:id)).to eq([announcement.id.to_s])
    expect(read_announcements).to eq(stock)
    expect(candidate_reads).to eq([token_read, owner_read, list_read])
  end

  it 'tracks an overdue owned token at the stock checkpoint before rendering, even if revoked', :aggregate_failures do
    travel_to(Time.at(1_800_000_000, 123_456_789, :nanosecond), with_usec: true) do
      announcement = Fabricate(:announcement, text: 'Server news', status_ids: nil)
      Fabricate(:announcement_reaction, announcement:, account: user.account, name: '👍')
      channel = "timeline:access_token:#{token.id}"
      allow(redis).to receive(:publish).and_call_original

      stock, native = [false, true].map do |candidate|
        token.update_columns(last_used_at: 25.hours.ago, last_used_ip: '192.0.2.10', revoked_at: 2.days.ago)
        result = read_with_serializer_trace(candidate:, headers: { 'REMOTE_ADDR' => '2001:db8::21' })
        expect(result.first).to eq(200)
        expect(result[1].sole).to include(id: announcement.id.to_s, reactions: [include(name: '👍', count: 1, me: true)])
        expect(token.reload).to have_attributes(last_used_at: Time.now.utc.floor(6), last_used_ip: IPAddr.new('2001:db8::21'))
        expect(token_selects).to eq(candidate ? [:typed] : %i(database cached))
        expect(@serializer_sources).to eq(candidate ? %i(direct direct) : %i(rails rails))

        auth_and_list = [token_read, owner_read, 'NativeApiAuthQueries::TrackLastUse', list_read]
        expect(query_labels.select { |label| auth_and_list.include?(label) }).to eq(candidate ? auth_and_list : [])
        expect(rails_token_sql.grep(/\AUPDATE/).size).to eq(candidate ? 0 : 1)
        expect(rails_token_sql).to be_empty if candidate
        result
      end
      expect(native).to eq(stock)
      expect(redis).to have_received(:publish).with(channel, { event: :kill }.to_json).twice
    end
  end

  it 'leaves overdue ownerless token tracking on the stock writer', :aggregate_failures do
    travel_to(Time.at(1_800_000_000)) do
      ownerless = Fabricate(:accessible_access_token, resource_owner_id: nil, scopes: 'read', last_used_at: Time.current)
      ClimateControl.modify DISALLOW_UNAUTHENTICATED_API_ACCESS: nil do
        stock, native = [false, true].map do |candidate|
          ownerless.update_columns(last_used_at: 25.hours.ago, last_used_ip: '192.0.2.10')
          result = read_announcements(candidate:, credential: ownerless.token, headers: { 'REMOTE_ADDR' => '192.0.2.11' })
          expect(result.first).to eq(422)
          expect(ownerless.reload).to have_attributes(last_used_at: Time.now.utc, last_used_ip: IPAddr.new('192.0.2.11'))
          expect(candidate_reads).to eq(candidate ? [token_read] : [])
          expect(query_labels).not_to include('NativeApiAuthQueries::TrackLastUse')
          expect(rails_token_sql).to include(a_string_starting_with('UPDATE'))
          result
        end
        expect(native).to eq(stock)
      end
    end
  end

  it 'retains the throttled token owner across an independent reassignment, then sees the new token row', :aggregate_failures do
    announcement = Fabricate(:announcement)
    replacement = Fabricate(:user)
    Fabricate(:announcement_mute, announcement:, account: replacement.account)
    token_id = token.id
    replacement_id = replacement.id

    stock, native = [false, true].map do |candidate|
      token.update_column(:resource_owner_id, user.id)
      after_throttle do
        Thread.new do
          Doorkeeper::AccessToken.with_connection(prevent_permanent_checkout: true) do
            Doorkeeper::AccessToken.where(id: token_id).update_all(resource_owner_id: replacement_id)
          end
        end.value
      end

      first = read_announcements(candidate:)
      expect(@interposed).to be(true)
      expect(first[1].sole).to include(id: announcement.id.to_s, read: false)
      expect(token_selects).to eq(candidate ? [:typed] : %i(database cached))
      second = read_announcements(candidate:)
      expect(second[1].sole).to include(id: announcement.id.to_s, read: true)
      [first, second]
    end
    expect(native).to eq(stock)
  end

  it 'uses the new token row when a same-request write invalidates the snapshot', :aggregate_failures do
    announcement = Fabricate(:announcement)
    replacement = Fabricate(:user)
    Fabricate(:announcement_mute, announcement:, account: replacement.account)
    stock, native = [false, true].map do |candidate|
      token.update_column(:resource_owner_id, user.id)
      after_throttle { Doorkeeper::AccessToken.where(id: token.id).update_all(resource_owner_id: replacement.id) }

      result = read_announcements(candidate:)
      expect(@interposed).to be(true)
      expect(result[1].sole).to include(id: announcement.id.to_s, read: true)
      expect(token_selects).to eq(candidate ? %i(typed database) : %i(database database))
      expect(candidate_reads).to eq(candidate ? [token_read] : [])
      result
    end
    expect(native).to eq(stock)
  end

  it 'sees an owner suspended on another connection after throttle classification', :aggregate_failures do
    account_id = user.account_id
    at = Time.current
    stock, native = [false, true].map do |candidate|
      Account.where(id: account_id).update_all(suspended_at: nil)
      after_throttle do
        Thread.new do
          Account.with_connection(prevent_permanent_checkout: true) { Account.where(id: account_id).update_all(suspended_at: at) }
        end.value
      end

      result = read_announcements(candidate:)
      expect(@interposed).to be(true)
      expect(result.first).to eq(403)
      expect(candidate_reads).to eq(candidate ? [token_read, owner_read] : [])
      result
    end
    expect(native).to eq(stock)
  end

  it 'keeps a cookie, query, format, noncanonical path and Rails transaction on stock', :aggregate_failures do
    Fabricate(:announcement)
    [{ headers: { 'Cookie' => 'other=value' } }, { url: "#{path}?offset=1" }, { url: "#{path}.json" }, { url: "#{path}/" }].each do |options|
      stock = read_announcements(candidate: false, **options)
      expect(read_announcements(**options)).to eq(stock)
      expect(candidate_reads).to be_empty
    end

    stock = read_announcements(candidate: false)
    ApplicationRecord.transaction do
      expect(Announcement.any_published?).to be(true)
      expect(read_announcements(release_connection: false)).to eq(stock)
      expect(candidate_reads).to be_empty
    end
  end

  private

  def read_announcements(candidate: true, credential: token.token, url: path, headers: {}, release_connection: true)
    @force_stock = !candidate
    headers = { 'Accept' => 'application/json', 'Authorization' => "Bearer #{credential}" }.merge(headers)
    ApplicationRecord.connection_pool.release_connection if release_connection
    @events = capture_notifications(/\A(?:sql\.(?:qsql(?:\.(?:setting|entity_cache))?|active_record)|spec\.announcement\.paint)\z/) { get url, headers: }
    [response.status, response.parsed_body, response.headers.slice('Link', 'Cache-Control', 'Content-Type', 'Vary', 'ETag', 'WWW-Authenticate')]
  ensure
    @force_stock = false
  end

  def query_labels
    @events.filter_map { |event| event.payload[:label] }
  end

  def candidate_reads
    query_labels.grep(/\A(?:NativeApiAuthQueries::(?:RequestToken|StatusCreateOwner|Lookup|Discriminator)|NativeAnnouncementQueries::DirectPublished)\z/)
  end

  def token_selects
    @events.filter_map do |event|
      if event.payload[:label] == token_read
        :typed
      elsif event.name == 'sql.active_record' && event.payload[:sql].to_s.match?(/\ASELECT "oauth_access_tokens"\.\* FROM "oauth_access_tokens"/)
        event.payload[:cached] ? :cached : :database
      end
    end
  end

  def rails_token_sql
    @events.filter_map do |event|
      sql = event.payload[:sql]
      sql if event.name == 'sql.active_record' && sql.to_s.include?('"oauth_access_tokens"')
    end
  end

  def observe_painter(*texts)
    allow(TextFormatter).to receive(:new).and_wrap_original do |new_formatter, text, *args|
      new_formatter.call(text, *args).tap do |formatter|
        next unless texts.include?(text)

        allow(formatter).to receive(:to_s).and_wrap_original do |paint|
          ActiveSupport::Notifications.instrument('spec.announcement.paint', text:) { paint.call }
        end
      end
    end
  end

  def read_with_serializer_trace(**options)
    @serializer_sources = []
    pool = ApplicationRecord.connection_pool
    observer = lambda do |event|
      # Qsql publishes before it releases the connection. Its stock source
      # leases the Rails adapter; the direct source never does.
      @serializer_sources << (pool.active_connection? ? :rails : :direct) if serializer_query(event)
    end
    ActiveSupport::Notifications.subscribed(observer, 'sql.qsql') { read_announcements(**options) }
  end

  def serializer_query(event)
    case event.payload[:label]
    when 'AnnouncementMuteQueries::Exists' then :mute
    when 'AnnouncementReactionQueries::GroupedCountsForAccount' then :reaction
    end
  end

  def painter_order
    @events.filter_map { |event| serializer_query(event) || (event.payload[:text] if event.name == 'spec.announcement.paint') }
  end

  def after_throttle
    @interposed = false
    bucket = "throttle_per_token_api:#{token.id}"
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
      count.call(key, period).tap do
        next if key != bucket || @interposed

        @interposed = yield == 1
      end
    end
  end
end
