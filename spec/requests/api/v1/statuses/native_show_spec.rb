# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed status show API' do
  include_context 'with API authentication', oauth_scopes: 'read:statuses'

  let(:status) { Fabricate(:status, account: user.account) }
  let(:path) { "/api/v1/statuses/#{status.id}" }

  before do
    allow(NativeStatusShow).to receive(:request_id).and_wrap_original do |predicate, request, **options|
      predicate.call(request, **options) unless @stock_show
    end
  end

  def read_status(url = path, request_headers: headers, request_env: {}, stock: false)
    @stock_show = stock
    pool = ApplicationRecord.connection_pool
    pool.release_connection unless pool.active_connection&.transaction_open?
    @sql_events = capture_notifications(/\Asql\.(?:active_record|qsql(?:\.(?:setting|entity_cache))?)\z/) do
      @show_events = capture_notifications('native.status_show') do
        get url, headers: { 'Accept' => 'application/json' }.merge(request_headers), env: request_env
      end
    end
    [response.status, response.body, response.headers.slice('Cache-Control', 'Vary', 'Content-Type', 'ETag', 'WWW-Authenticate')]
  end

  def show_paths
    @show_events.map { |event| event.payload[:path] }
  end

  def candidate_reads
    @sql_events.filter_map { |event| event.payload[:label] }.grep(/\ANative(?:ApiAuth|StatusShow)Queries::/)
  end

  def token_and_status_reads
    @sql_events.filter_map do |event|
      case event.payload[:label]
      when 'DoorkeeperQueries::AccessTokenQueries::FindByToken' then :token
      when 'StatusGraphQueries::FindStatus' then :status
      end
    end
  end

  it 'keeps an open Rails transaction on stock without changing the explicit renderer', :aggregate_failures do
    stock = read_status(stock: true)
    ApplicationRecord.transaction(requires_new: true) do
      expect(ApplicationRecord.connection_pool.active_connection).to be_transaction_open
      events = capture_notifications('sql.qsql') { expect(read_status).to eq(stock) }
      expect(show_paths).to be_empty
      expect(events.filter_map { |event| event.payload[:label] }).not_to include('NativeStatusContextQueries::RootStatus', 'NativeApiAuthQueries::RequestToken')

      experiment = capture_notifications('native.status_read') do
        read_status(request_headers: headers.merge('X-Qsql-Native' => '1'))
      end
      expect(response).to have_http_status(:ok)
      expect(experiment.first.payload).to include(endpoint: :status, path: :native)
      expect(show_paths).to be_empty
    end
  end

  describe 'on committed rows', :clean_committed_records, use_transactional_tests: false do
    before do
      allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
      token.update!(last_used_at: Time.current)
    end

    def in_another_connection(&mutation)
      Thread.new do
        ApplicationRecord.with_connection(prevent_permanent_checkout: true, &mutation)
      end.value
    end

    def after_throttle(&mutation)
      bucket = "throttle_per_token_api:#{token.id}"
      allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
        count.call(key, period).tap { mutation.call if key == bucket }
      end
    end

    def before_status_lookup(&mutation)
      allow(Api::V1::StatusesController).to receive(:new).and_wrap_original do |build|
        build.call.tap do |controller|
          allow(controller).to receive(:require_not_suspended!).and_wrap_original do |check|
            check.call.tap { mutation.call }
          end
        end
      end
    end

    it 'keeps the single-object response, flags, filters, and cache headers on the REST serializer', :aggregate_failures do
      status.text = 'A status to filter'
      Posting::Revision.commit!(status)
      FavouriteRepository.create!(account: user.account, status:)
      BookmarkRepository.create_or_find!(account: user.account, status:)
      user.account.mute_conversation!(status.conversation)
      Fabricate(:status_pin, account: user.account, status:)
      boost = Fabricate(:status, account: user.account, reblog: status)
      StatusFixture.write_row(boost, deleted_at: Time.current)
      repository = FilterRepository.new(user.account)
      filter = repository.create!(Filters::Category.new(phrase: 'A filter', context: %w(home), action: :hide, keywords_attributes: [{ keyword: 'to filter' }]))
      repository.create_status_rule!(filter.id, status_id: status.id)

      stock = read_status(stock: true)
      expect(stock.first).to eq(200)
      expect(response.parsed_body).to include(id: status.id.to_s, favourited: true, reblogged: false, bookmarked: true, muted: true, pinned: true,
                                              filtered: [include(keyword_matches: ['to filter'], status_matches: [status.id.to_s])])
      Rails.cache.delete("filters:v3:#{user.account.id}")

      sql = capture_notifications(/\Asql\.(active_record|qsql)\z/) { expect(read_status).to eq(stock) }
      expect(show_paths).to eq([:typed])
      expect(sql.filter_map { |event| event.payload[:label] }).to include(
        'NativeApiAuthQueries::RequestToken', 'NativeApiAuthQueries::StatusCreateOwner', 'NativeStatusContextQueries::RootStatus',
        'HomeStatusPageQueries::Payloads', 'NativeTimelineRelationshipQueries::StatusFlags', 'FilterCacheQueries::Rules'
      )
      ar_reads = sql.filter_map { |event| event.payload[:sql] if event.name == 'sql.active_record' }
      expect(ar_reads).not_to include(a_string_matching(/\b(?:FROM|JOIN)\s+"?(?:oauth_access_tokens|users|accounts|statuses|polls|follows|status_stats|account_stats)\b/i))
    end

    it 'renders a reply, its application and mentions without loading the parent or mutable post records' do
      parent = Fabricate(:status)
      child = Fabricate(:status, account: user.account, thread: parent, application: Fabricate(:application))
      Fabricate(:mention, status: child, account: parent.account)
      url = "/api/v1/statuses/#{child.id}"
      expected = read_status(url, stock: true)
      expect(response.parsed_body).to include(in_reply_to_id: parent.id.to_s, mentions: [include(id: parent.account_id.to_s)], application: include(name: child.application.name))

      expect(Status).not_to receive(:instantiate)
      expect(Conversation).not_to receive(:instantiate)
      expect(Mention).not_to receive(:instantiate)
      expect(read_status(url)).to eq(expected)
      expect(show_paths).to eq([:typed])
    end

    it 'keeps visibility, missing and discarded rows on the same 404 response', :aggregate_failures do
      author = Fabricate(:account)
      private_status = Fabricate(:status, account: author, visibility: :private)
      direct = Fabricate(:status, account: author, visibility: :direct)
      Fabricate(:mention, account: user.account, status: direct, silent: true)
      blocked_author = Fabricate(:account)
      blocked = Fabricate(:status, account: blocked_author)
      blocked_author.block!(user.account)
      discarded = Fabricate(:status, account: author)
      StatusFixture.write_row(discarded, deleted_at: Time.current)

      [[private_status.id, 404], [direct.id, 200], [blocked.id, 404], [discarded.id, 404], [2**63 - 1, 404]].each do |id, code|
        url = "/api/v1/statuses/#{id}"
        stock = read_status(url, stock: true)
        expect(stock.first).to eq(code)
        expect(read_status(url)).to eq(stock)
        expect(show_paths).to eq([:typed])
      end
      user.account.follow!(author)
      url = "/api/v1/statuses/#{private_status.id}"
      stock = read_status(url, stock: true)
      expect(stock.first).to eq(200)
      expect(read_status(url)).to eq(stock)
      expect(show_paths).to eq([:typed])
    end

    it 'uses the ordinary cached settings and rendering role on cold setting reads', :aggregate_failures do
      allow(Rails.application.config.x).to receive(:email_subscriptions).and_return(true)
      allow(Setting).to receive(:[]).and_call_original
      Setting['noindex'] = true
      Setting['email_subscriptions'] = true

      stock = read_status(stock: true)
      expect(response.parsed_body[:account]).to include(noindex: true, email_subscriptions: false)
      %w(noindex email_subscriptions).each { |key| Rails.cache.delete(Setting.cache_key(key)) }

      events = capture_notifications('sql.qsql.setting') { expect(read_status).to eq(stock) }
      expect(show_paths).to eq([:typed])
      expect(events.map { |event| event.payload[:label] }).to eq(['SettingQueries::ByKey'] * 2)
      expect(Setting).to have_received(:[]).with('email_subscriptions', source: HomeStatusRenderReads)
      expect(Rails.cache.read(Setting.cache_key('email_subscriptions'))).to be true
    end

    it 'uses the published media and poll reads while keeping the stock response', :aggregate_failures do
      media = Fabricate(:media_attachment, account: Fabricate(:account, suspended: true))
      photo = Fabricate(:status, media_attachments: [media], ordered_media_attachment_ids: [media.id])
      owner = Fabricate(:remote_account)
      poll = Fabricate(:poll, account: owner, status:)
      allow(CustomEmoji).to receive(:from_text).and_call_original
      status.preloadable_poll = poll
      Posting::Revision.commit!(status)
      Fabricate(:poll_vote, poll:, account: user.account, choice: 1)

      stock = read_status(stock: true)
      expect(response.parsed_body[:poll]).to include(id: poll.id.to_s, voted: true, own_votes: [1])
      events = capture_notifications('sql.qsql') { expect(read_status).to eq(stock) }
      expect(show_paths).to eq([:typed])
      expect(events.filter_map { |event| event.payload[:label] }).to include('PollVoteQueries::Voted', 'PollVoteQueries::Choices')
      expect(CustomEmoji).to have_received(:from_text).with(poll.options.join(' '), owner.domain, source: GroupedNotificationPollReads)
      expect(response.parsed_body[:poll]).to include(voted: true, own_votes: [1])

      photo_path = "/api/v1/statuses/#{photo.id}"
      stock_photo = read_status(photo_path, stock: true)
      expect(read_status(photo_path)).to eq(stock_photo)
      expect(show_paths).to eq([:typed])
      expect(response.parsed_body[:media_attachments].first[:url]).to eq(REST::MediaAttachmentSerializer.new(media).media_proxy_url(media.id, :original))
    end

    it 'reuses the stock token snapshot but sees a viewer suspended after throttling', :aggregate_failures do
      owner_id = user.account_id
      now = Time.current
      after_throttle do
        in_another_connection { AccountInterposition.suspend(owner_id, at: now) }
      end

      stock = read_status(stock: true)
      expect(stock.first).to eq(403)
      user.account.update_column(:suspended_at, nil)

      expect(read_status).to eq(stock)
      expect(candidate_reads).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner))
      expect(show_paths).to be_empty
    end

    it 'keeps scope denial and suspended viewers on stock semantics', :aggregate_failures do
      token.update!(scopes: 'write:statuses')
      stock = read_status(stock: true)
      expect(stock.first).to eq(403)
      expect(read_status).to eq(stock)
      token.update!(scopes: 'read:statuses')
      user.account.update!(suspended_at: Time.current)
      stock = read_status(stock: true)
      expect(stock.first).to eq(403)
      expect(read_status).to eq(stock)
    end

    it 'keeps Authorization-bearing responses private and anonymous public responses cacheable', :aggregate_failures do
      token.update!(resource_owner_id: nil)

      [[headers, 'private, no-store'], [{}, a_string_including('public')]].each do |request_headers, cache_control|
        stock = read_status(request_headers:, stock: true)
        expect(stock.first).to eq(200)
        expect(stock.last).to include('cache-control' => cache_control, 'vary' => a_string_including('Authorization'))
        expect(read_status(request_headers:)).to eq(stock)
        if request_headers.empty?
          expect(candidate_reads - ['NativeApiAuthQueries::FindEveryone']).to be_empty
        else
          expect(candidate_reads).to eq(%w(NativeApiAuthQueries::RequestToken))
        end
        expect(show_paths).to eq(request_headers.empty? ? [:typed] : [])
      end
    end

    it 'keeps anonymous visibility denials on the same cacheable route', :aggregate_failures do
      %i(private direct limited).each do |visibility|
        hidden = Fabricate(:status, visibility:)
        url = "/api/v1/statuses/#{hidden.id}"
        stock = read_status(url, request_headers: {}, stock: true)
        expect(stock.first).to eq(404)
        expect(read_status(url, request_headers: {})).to eq(stock)
        expect(show_paths).to eq([:typed])
        expect(candidate_reads).to be_empty
      end
    end

    it 'keeps cookie and alternate authorization requests outside anonymous reads' do
      [{ request_headers: { 'Cookie' => 'probe=present' } }, { request_headers: {}, request_env: { 'X-HTTP_AUTHORIZATION' => 'Bearer no-such-token' } }].each do |options|
        stock = read_status(**options, stock: true)
        expect(read_status(**options)).to eq(stock)
        expect(show_paths).to be_empty
      end
    end

    it 'falls back after recoverable root and payload read failures' do
      stock = read_status(stock: true)
      [NativeStatusContextQueries::RootStatus, HomeStatusPageQueries::Payloads].each do |query|
        allow(query).to receive(:call).and_raise(PG::QueryCanceled)
        expect(read_status).to eq(stock)
        expect(show_paths).to eq([:fallback])
        allow(query).to receive(:call).and_call_original
      end
    end

    it 'reuses the direct token and looks up the missing ownerless status after authorization', :aggregate_failures do
      token.update!(resource_owner_id: nil)
      missing = "/api/v1/statuses/#{(2**63) - 1}"

      stock = read_status(missing, stock: true)
      expect(stock.first).to eq(404)
      expect(token_and_status_reads).to eq(%i(token token status))

      expect(read_status(missing)).to eq(stock)
      expect(candidate_reads).to eq(%w(NativeApiAuthQueries::RequestToken))
      expect(token_and_status_reads).to eq([:status])
      expect(show_paths).to be_empty
    end

    it 'independently authenticates both readers if there is no shared snapshot', :aggregate_failures do
      token.update!(resource_owner_id: nil)
      missing = "/api/v1/statuses/#{(2**63) - 1}"
      stock = read_status(missing, stock: true)
      expect(stock.first).to eq(404)
      allow(NativeApiAuth).to receive(:capture_request_token).and_return(nil)

      expect(read_status(missing)).to eq(stock)
      expect(candidate_reads).to be_empty
      expect(token_and_status_reads).to eq(%i(token token status))
    end

    include_context 'with the standalone writer'

    it 'projects standalone status bodies after ordinary bearer authorization without a Rails snapshot' do
      url = path
      direct = Fabricate(:status, visibility: :direct)
      hidden = "/api/v1/statuses/#{direct.id}"
      expected = read_status(url, stock: true)
      expected_hidden = read_status(hidden, stock: true)
      expect(expected_hidden.first).to eq(404)
      allow(NativeApiAuth).to receive(:capture_request_token).and_return(nil)
      allow(HomeTimelineDatabase).to receive(:ar_free?).and_return(true)

      with_standalone_writer do
        expect(Mastodon::RequestToken.during_request { read_status(url) }).to eq(expected)
        expect(show_paths).to eq([:typed])
        expect(token_and_status_reads).to eq([:token])
        expect(Mastodon::RequestToken.during_request { read_status(hidden) }).to eq(expected_hidden)
        expect(show_paths).to eq([:typed])
        expect(Mastodon::RequestToken.during_request { read_status("#{url}?extra=1") }).to eq(expected)
        expect(show_paths).to be_empty
      end
    end

    it 'holds the Rack token across external revocation in standalone and direct requests', :aggregate_failures do
      token.update!(resource_owner_id: nil)
      missing = "/api/v1/statuses/#{(2**63) - 1}"
      token_id = token.id
      now = Time.current
      after_throttle do
        in_another_connection do |connection|
          connection.raw_connection.exec_params('UPDATE oauth_access_tokens SET revoked_at = $1 WHERE id = $2', [now, token_id]).cmd_tuples
        end
      end

      standalone = with_standalone_writer do
        Mastodon::RequestToken.during_request { read_status(missing, stock: true) }.tap do |result|
          expect(result.first).to eq(404)
          expect(token_and_status_reads).to eq(%i(token status))
          expect(token.reload.revoked_at).to be_present
          expect(Mastodon::RequestToken.during_request { read_status(missing, stock: true) }.first).to eq(401)
        end
      end
      token.update_column(:revoked_at, nil)

      expect(read_status(missing)).to eq(standalone)
      expect(candidate_reads).to eq(%w(NativeApiAuthQueries::RequestToken))
      expect(token_and_status_reads).to eq([:status])
      expect(token.reload.revoked_at).to be_present
      expect(read_status(missing).first).to eq(401)
      expect(candidate_reads).to eq(%w(NativeApiAuthQueries::RequestToken))
    end

    it 'uses stock authorization when a write clears the snapshot before the controller claims it', :aggregate_failures do
      token.update!(resource_owner_id: nil)
      missing = "/api/v1/statuses/#{(2**63) - 1}"
      after_throttle { token.update_column(:revoked_at, Time.current) }

      stock = read_status(missing, stock: true)
      expect(stock.first).to eq(401)
      token.update_column(:revoked_at, nil)

      expect(read_status(missing)).to eq(stock)
      expect(candidate_reads).to eq(%w(NativeApiAuthQueries::RequestToken))
      expect(token_and_status_reads).to eq([:token])
      expect(show_paths).to be_empty
    end

    it 'keeps the same ownerless token snapshot as stock when revocation commits before the status lookup', :aggregate_failures do
      token.update!(resource_owner_id: nil)
      missing = "/api/v1/statuses/#{(2**63) - 1}"
      # Revoke after locale and tracking have used the token, but before show
      # looks up the status. The same callback is hit by both implementations.
      before_status_lookup do
        ApplicationRecord.with_connection(prevent_permanent_checkout: true) do
          token.update_column(:revoked_at, Time.current)
        end
      end

      stock = read_status(missing, stock: true)
      expect(stock.first).to eq(404)
      expect(token.reload.revoked_at).to be_present
      token.update_column(:revoked_at, nil)

      expect(read_status(missing)).to eq(stock)
      expect(candidate_reads).to eq(%w(NativeApiAuthQueries::RequestToken))
      expect(token.reload.revoked_at).to be_present
      expect(read_status(missing).first).to eq(401)
    end

    it 'sees a public status committed after the ownerless controller token read', :aggregate_failures do
      token.update!(resource_owner_id: nil)
      id = 110_224_538_612_341_312
      url = "/api/v1/statuses/#{id}"
      expect(read_status(url, stock: true).first).to eq(404)
      author = user.account
      id_to_insert = id
      before_status_lookup do
        if id_to_insert
          in_another_connection { Fabricate(:status, id: id_to_insert, account: author, visibility: :public) }
          id_to_insert = nil
        end
      end

      expect(read_status(url, stock: true).first).to eq(200)
      expect(response.parsed_body[:id]).to eq(id.to_s)

      id_to_insert = id + 1
      candidate_url = "/api/v1/statuses/#{id_to_insert}"
      actual = read_status(candidate_url)
      expect(actual.first).to eq(200)
      expect(response.parsed_body[:id]).to eq((id + 1).to_s)
      expect(candidate_reads).to eq(%w(NativeApiAuthQueries::RequestToken))
      expect(actual).to eq(read_status(candidate_url, stock: true))
    end

    it 'does not reuse a positive status snapshot from before the ownerless visibility check', :aggregate_failures do
      token.update!(resource_owner_id: nil)
      status_id = status.id
      before_status_lookup do
        in_another_connection { StatusFixture.write_row(Status.find(status_id), visibility: :private) }
      end

      stock = read_status(stock: true)
      expect(stock.first).to eq(404)
      StatusFixture.write_row(status, visibility: :public)

      expect(read_status).to eq(stock)
      expect(candidate_reads).to eq(%w(NativeApiAuthQueries::RequestToken))
    end

    it 'keeps stock last-use tracking and the stock status lookup for a stale ownerless token', :aggregate_failures do
      token.update!(resource_owner_id: nil, last_used_at: nil)
      missing = "/api/v1/statuses/#{(2**63) - 1}"

      stock = read_status(missing, stock: true)
      expect(stock.first).to eq(404)
      last_used_ip = token.reload.last_used_ip
      token.update_columns(last_used_at: nil, last_used_ip: nil)

      expect(read_status(missing)).to eq(stock)
      expect(candidate_reads).to eq(%w(NativeApiAuthQueries::RequestToken))
      expect(token_and_status_reads).to include(:status)
      expect(token.reload.last_used_at).to be_present
      expect(token.last_used_ip).to eq(last_used_ip)
    end

    it 'does not treat an ownerless token as a user when anonymous API access is disabled', :aggregate_failures do
      token.update!(resource_owner_id: nil)
      ClimateControl.modify(DISALLOW_UNAUTHENTICATED_API_ACCESS: 'true') do
        stock = read_status(stock: true)
        expect(stock.first).to eq(401)
        expect(read_status).to eq(stock)
        expect(show_paths).to be_empty
      end
    end

    it 'keeps ambiguous header and parameter credentials on stock authorization', :aggregate_failures do
      StatusFixture.write_row(status, visibility: :private)
      url = "#{path}?access_token=#{token.token}"
      stock = read_status(url, stock: true)
      expect(stock.first).to eq(404)
      expect(read_status(url)).to eq(stock)
      expect(candidate_reads).to be_empty
      expect(show_paths).to be_empty
    end

    it 'falls back for complex fields, query parameters, scopes, replicas, and explicit auth' do
      Fabricate(:tagged_object, status:, object: Fabricate(:collection, account: status.account))
      stock = read_status(stock: true)
      expect(read_status).to eq(stock)
      expect(show_paths).to eq([:fallback])

      ["#{path}?source=true", "#{path}/", "#{path}.json", "/api/v1/statuses/0#{status.id}"].each do |url|
        expected = read_status(url, stock: true)
        expect(read_status(url)).to eq(expected)
        expect(candidate_reads).to be_empty
        expect(show_paths).to be_empty
      end

      # A private row must not be exposed when the direct reader is disabled.
      hidden = Fabricate(:status, visibility: :private)
      ApplicationRecord.transaction do
        ApplicationRecord.lease_connection
        expect(read_status("/api/v1/statuses/#{hidden.id}").first).to eq(404)
        expect(show_paths).to be_empty
      end

      ClimateControl.modify(REPLICA_DB_NAME: 'configured') do
        expect(read_status).to eq(stock)
        expect(show_paths).to be_empty
      end
      expect(read_status(request_headers: headers.merge('X-Qsql-Native-Auth' => '1'))).to eq(stock)
      expect(show_paths).to be_empty
    end
  end
end
