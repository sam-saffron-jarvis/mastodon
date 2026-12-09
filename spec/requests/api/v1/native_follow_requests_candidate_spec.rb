# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Direct browser follow requests candidate', :clean_committed_records, use_transactional_tests: false do
  let(:path) { '/api/v1/follow_requests' }
  let(:user) { Fabricate(:user, account_attributes: { locked: true }) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:follows', last_used_at: Time.current) }
  let(:ownerless) { Fabricate(:accessible_access_token, resource_owner_id: nil, scopes: 'read:follows', last_used_at: Time.current) }
  let(:token_read) { 'NativeApiAuthQueries::RequestToken' }
  let(:owner_read) { 'NativeApiAuthQueries::StatusCreateOwner' }
  let(:page_read) { 'NativeTimelineAccountQueries::FollowRequests' }

  around do |example|
    pools = HomeTimelineDatabase.instance_variable_get(:@pools)
    writer_config = HomeTimelineDatabase.instance_variable_get(:@writer_config)
    config = ApplicationRecord.connection_pool.db_config
    direct = HomeTimelineDatabase.send(:build_pool, config, Rails.application.config.qsql)
    HomeTimelineDatabase.instance_variable_set(:@writer_config, config)
    HomeTimelineDatabase.instance_variable_set(:@pools, { writing: direct, reading: direct }.freeze)
    example.run
  ensure
    HomeTimelineDatabase.instance_variable_set(:@pools, pools)
    HomeTimelineDatabase.instance_variable_set(:@writer_config, writer_config)
    direct&.disconnect!
  end

  it 'matches the baseline full page, filtering before limiting and linking by request IDs', :aggregate_failures do
    role = Fabricate(:user_role, color: '#335577', highlighted: true)
    local = Fabricate(:user, role:, account_attributes: { locked: true, discoverable: true, display_name: 'Local & ready', note: 'Visit https://example.org' }).account
    local.account_stat.update!(statuses_count: 8)
    user.account.follow!(local)
    previous_noindex = Setting.noindex
    Setting.noindex = true
    silenced = Fabricate(:remote_account, silenced: true, note: '<p>Remote &amp; quiet</p>')
    requests = Fabricate.times(38, :remote_account).map { |remote| incoming(remote) }
    requests += [incoming(silenced), incoming(local)]
    suspended = Fabricate(:remote_account)
    deleted = Fabricate(:remote_account)
    incoming(suspended)
    incoming(deleted)
    suspended.update_column(:suspended_at, Time.current)
    deleted.update_column(:requested_deletion_at, Time.current)
    fabricate_follow_request
    allow(NativeFollowRequests).to receive(:load).and_call_original

    baseline = read_requests(candidate: false)
    expect(baseline.first).to eq(200)
    expect(baseline[1].pluck(:id)).to eq(requests.reverse.map { |request| request.account_id.to_s })
    expect(baseline[1][0]).to include(noindex: true, statuses_count: 8, roles: [include(id: role.id.to_s)], feature_approval: include(current_user: 'automatic'))
    expect(baseline[1][1]).to include(id: silenced.id.to_s, limited: true)

    expect(read_requests).to eq(baseline)
    expect(response).to include_pagination_headers(
      next: api_v1_follow_requests_url(max_id: requests.first.id),
      prev: api_v1_follow_requests_url(since_id: requests.last.id)
    )
    expect(candidate_reads).to eq([token_read, owner_read, page_read])
    expect(token_selects).to eq([:typed])
    expect(NativeFollowRequests).to have_received(:load).once
  ensure
    Setting.noindex = previous_noindex unless previous_noindex.nil?
  end

  it 'returns the same empty page without a Link when all requests belong to other accounts', :aggregate_failures do
    fabricate_follow_request

    baseline = read_requests(candidate: false)
    expect(baseline.first(2)).to eq([200, []])
    expect(baseline.last).not_to have_key('Link')
    expect(read_requests).to eq(baseline)
    expect(candidate_reads).to eq([token_read, owner_read, page_read])
  end

  it 'keeps the baseline serializer for unsupported profiles', :aggregate_failures do
    moved = Fabricate(:remote_account)
    incoming(Fabricate(:remote_account, moved_to_account: moved))
    incoming(Fabricate(:user, account_attributes: { note: 'Mention @someone' }).account)
    allow(NativeFollowRequests).to receive(:load).and_call_original

    baseline = read_requests(candidate: false)
    expect(baseline.first).to eq(200)
    expect(baseline[1]).to include(include(moved: include(id: moved.id.to_s)))
    expect(read_requests).to eq(baseline)
    expect(candidate_reads).to eq([token_read, owner_read, page_read])
    expect(NativeFollowRequests).to have_received(:load).twice
  end

  it 'leaves cursor, format, noncanonical URL, parameter/proxy credentials, cookie and anonymous requests on the baseline', :aggregate_failures do
    follow_request = incoming(Fabricate(:remote_account))
    requests = [
      { url: "#{path}?limit=1&since_id=#{follow_request.id}" },
      { url: "#{path}.json" },
      { url: "#{path}/" },
      { url: "#{path}?#{URI.encode_www_form(access_token: token.token)}", credential: nil },
      { credential: nil, headers: { 'X_HTTP_AUTHORIZATION' => "Bearer #{token.token}" } },
      { headers: { 'Cookie' => 'unrelated=1' } },
      { credential: nil },
    ]
    requests.each do |options|
      baseline = read_requests(**options, candidate: false)
      expect(read_requests(**options)).to eq(baseline)
      expect(candidate_reads).to be_empty
    end
  end

  it 'does not use the snapshot or renderer in a Rails-owned transaction', :aggregate_failures do
    incoming(Fabricate(:remote_account))
    baseline = read_requests(candidate: false)

    ApplicationRecord.transaction do
      expect(Account.exists?(user.account_id)).to be(true)
      expect(read_requests(release_connection: false)).to eq(baseline)
      expect(candidate_reads).to be_empty
    end
  end

  it 'keeps warm ownerless rejections on one token read and never reads a page', :aggregate_failures do
    { nil => 422, 'true' => 401 }.each do |restricted, status|
      ClimateControl.modify DISALLOW_UNAUTHENTICATED_API_ACCESS: restricted do
        baseline = read_requests(candidate: false, credential: ownerless)
        expect(baseline.first).to eq(status)
        expect(token_selects).to eq(%i[database cached])
        expect(read_requests(credential: ownerless)).to eq(baseline)
        expect(candidate_reads).to eq([token_read])
        expect(token_selects).to eq([:typed])
      end
    end
  end

  it 'reuses the cached token until the next request when revocation is committed independently', :aggregate_failures do
    id = ownerless.id
    at = Time.current
    after_throttle(ownerless) do
      Thread.new { Doorkeeper::AccessToken.with_connection(prevent_permanent_checkout: true) { Doorkeeper::AccessToken.where(id:).update_all(revoked_at: at) } }.value
    end

    ClimateControl.modify DISALLOW_UNAUTHENTICATED_API_ACCESS: nil do
      expect(read_requests(credential: ownerless).first).to eq(422)
      expect(candidate_reads).to eq([token_read])
      expect(@interposed).to be(true)
      expect(read_requests(credential: ownerless).first).to eq(401)
      expect(candidate_reads).to eq([token_read])
    end
  end

  it 'abandons the captured token when an interposed write clears the same request cache', :aggregate_failures do
    after_throttle(ownerless) { Doorkeeper::AccessToken.where(id: ownerless.id).update_all(scopes: 'write:follows') }

    expect(read_requests(credential: ownerless).first).to eq(403)
    expect(@interposed).to be(true)
    expect(candidate_reads).to eq([token_read])
    expect(token_selects).to eq(%i[typed database])
  end

  it 'sees suspension of the owner committed after throttling and does not read a page', :aggregate_failures do
    account_id = user.account_id
    at = Time.current
    after_throttle(token) do
      Thread.new { Account.with_connection(prevent_permanent_checkout: true) { Account.where(id: account_id).update_all(suspended_at: at) } }.value
    end

    expect(read_requests.first).to eq(403)
    expect(@interposed).to be(true)
    expect(candidate_reads).to eq([token_read, owner_read])
  end

  it 'tracks a cold revoked token at the stock clock before publishing its streaming kill', :aggregate_failures do
    travel_to(Time.at(1_800_000_000, 123_456_789, :nanosecond), with_usec: true) do
      stale = 25.hours.ago
      headers = { 'REMOTE_ADDR' => '2001:db8::21' }
      token.update_columns(last_used_at: stale, last_used_ip: '192.0.2.10', revoked_at: 2.days.ago)
      baseline = read_requests(candidate: false, headers:)
      expect(baseline.first).to eq(401)
      stock_ip = token.reload.last_used_ip
      expect(stock_ip).to eq(IPAddr.new('2001:db8::21'))
      expect(token.last_used_at).to eq(Time.now.utc.floor(6))

      token.update_columns(last_used_at: stale, last_used_ip: '192.0.2.10')
      channel = "timeline:access_token:#{token.id}"
      kill = { event: :kill }.to_json
      allow(redis).to receive(:publish).and_call_original
      allow(redis).to receive(:publish).with(channel, kill).and_wrap_original do |publish, *args|
        expect(token.reload).to have_attributes(last_used_at: Time.now.utc.floor(6), last_used_ip: stock_ip)
        publish.call(*args)
      end

      expect(read_requests(headers:)).to eq(baseline)
      expect(candidate_reads).to eq([token_read, owner_read])
      expect(query_labels).to include('NativeApiAuthQueries::TrackLastUse')
      expect(redis).to have_received(:publish).with(channel, kill).once
    end
  end

  it 'does not track an expired token at the daily cutoff', :aggregate_failures do
    travel_to(Time.at(1_800_000_000)) do
      at_cutoff = 24.hours.ago
      token.update_columns(created_at: 2.days.ago, expires_in: 60, last_used_at: at_cutoff, last_used_ip: '192.0.2.10')
      headers = { 'REMOTE_ADDR' => '192.0.2.11' }
      baseline = read_requests(candidate: false, headers:)
      expect(baseline.first).to eq(401)
      expect(read_requests(headers:)).to eq(baseline)
      expect(candidate_reads).to eq([token_read, owner_read])
      expect(query_labels).not_to include('NativeApiAuthQueries::TrackLastUse')
      expect(token.reload).to have_attributes(last_used_at: at_cutoff, last_used_ip: IPAddr.new('192.0.2.10'))
    end
  end

  it 'creates a missing Everyone role lazily, after token tracking and before the page read', :aggregate_failures do
    id = UserRole::EVERYONE_ROLE_ID
    saved_role = UserRole.find_by(id:)&.attributes
    travel_to(Time.at(1_800_000_000, 123_456, :microsecond), with_usec: true) do
      user.update_columns(role_id: nil, otp_required_for_login: false)
      token.update_column(:last_used_at, nil)
      UserRole.where(id:).delete_all
      baseline = read_requests(candidate: false)
      expect(baseline.first).to eq(200)
      stock_role = UserRole.find(id).attributes

      token.update_column(:last_used_at, nil)
      UserRole.where(id:).delete_all
      expect(read_requests).to eq(baseline)
      expected = [token_read, owner_read, 'NativeApiAuthQueries::TrackLastUse', 'NativeApiAuthQueries::FindEveryone', 'NativeApiAuthQueries::InsertEveryone', page_read]
      expect(query_labels.select { |label| expected.include?(label) }).to eq(expected)
      expect(UserRole.find(id).attributes).to eq(stock_role)
      expect(token.reload.last_used_at).to eq(Time.now.utc)
    end
  ensure
    saved_role ? UserRole.upsert(saved_role) : UserRole.where(id:).delete_all
  end

  private

  def incoming(account)
    fabricate_follow_request(account:, target_account: user.account)
  end

  def read_requests(candidate: true, credential: token, url: path, headers: {}, release_connection: true)
    headers = { 'Accept' => 'application/json' }.merge(headers)
    headers['Authorization'] = "Bearer #{credential.token}" if credential
    ApplicationRecord.connection_pool.release_connection if release_connection
    ClimateControl.modify QSQL_FOLLOW_REQUESTS_EXPERIMENT: (candidate ? nil : '0') do
      @events = capture_notifications(/\Asql\.(?:qsql|active_record)\z/) { get url, headers: }
    end
    [response.status, response.parsed_body, response.headers.slice('Link', 'Cache-Control', 'Content-Type', 'Vary', 'ETag', 'WWW-Authenticate')]
  end

  def query_labels
    @events.filter_map { |event| event.payload[:label] if event.name == 'sql.qsql' }
  end

  def candidate_reads
    query_labels.grep(/\A(?:NativeApiAuthQueries::(?:RequestToken|StatusCreateOwner|Lookup|Discriminator)|NativeTimelineAccountQueries::FollowRequests)\z/)
  end

  def token_selects
    @events.filter_map do |event|
      if event.payload[:label] == token_read
        :typed
      elsif event.name == 'sql.active_record' && event.payload[:sql].to_s.match?(/\ASELECT .* FROM "oauth_access_tokens"/m)
        event.payload[:cached] ? :cached : :database
      end
    end
  end

  def after_throttle(credential)
    bucket = "throttle_per_token_api:#{credential.id}"
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
      count.call(key, period).tap do
        next if key != bucket || @interposed

        @interposed = yield == 1
      end
    end
  end
end
