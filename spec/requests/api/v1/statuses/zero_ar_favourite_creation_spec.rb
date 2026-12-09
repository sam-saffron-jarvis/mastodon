# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Zero-AR favourite creation diagnostic', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:favourites') }
  let(:status) { Fabricate(:status, language: 'en', created_at: 1.minute.ago, text: 'Plain & filtered') }
  let(:path) { "/api/v1/statuses/#{status.id}/favourite" }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:activity_key) { "activity:interactions:#{Time.now.utc.beginning_of_day.to_i}" }
  let(:trend_key) { "trending_statuses:used:#{Time.now.utc.beginning_of_day.to_i}" }

  around do |example|
    pools = HomeTimelineDatabase.instance_variable_get(:@pools)
    writer_config = HomeTimelineDatabase.instance_variable_get(:@writer_config)
    config = ApplicationRecord.connection_pool.db_config
    pool = HomeTimelineDatabase.send(:build_pool, config, Rails.application.config.qsql)
    HomeTimelineDatabase.instance_variable_set(:@writer_config, config)
    HomeTimelineDatabase.instance_variable_set(:@pools, { writing: pool, reading: pool }.freeze)
    ClimateControl.modify(QSQL_FAVOURITE_CREATE_ZERO_AR_EXPERIMENT: '1', QSQL_FAVOURITE_CREATE_EXPERIMENT: nil) { example.run }
  ensure
    HomeTimelineDatabase.instance_variable_set(:@pools, pools)
    HomeTimelineDatabase.instance_variable_set(:@writer_config, writer_config)
    pool&.disconnect!
  end

  before do
    allow(Chewy).to receive(:enabled?).and_return(false)
    UserRole.everyone
    path
    headers
  end

  it 'dispatches the first fresh Rack request through hybrid auth, write, and rendering without AR events or checkouts', :aggregate_failures do
    # The previous favourite receipt's fixture did not seed Everyone. Keep
    # the request's role bootstrap inside the measurement, not in setup.
    everyone = UserRole.everyone.attributes
    Fabricate(:custom_filter_keyword, custom_filter: Fabricate(:custom_filter, account: user.account), keyword: 'filtered')
    UserRole.delete(UserRole::EVERYONE_ROLE_ID)
    Rails.cache.delete("filters:v3:#{user.account_id}")
    Rails.cache.delete(Setting.cache_key('noindex'))
    Rails.cache.delete(IpBlock::CACHE_KEY)
    allow(Mastodon::Feature).to receive(:fasp_enabled?).and_return(true)

    # Production resolves these types at boot, before any measured request.
    [Account, AccountStat, Conversation, Doorkeeper::AccessToken, Doorkeeper::Application, Status, StatusStat, User, UserRole, WebauthnCredential].each do |model|
      model.load_schema
      model.primary_key
    end
    ar_pool = ApplicationRecord.connection_pool
    ar_pool.release_connection
    measuring = true
    checkouts = []
    allow(ar_pool).to receive(:checkout).and_wrap_original do |checkout, *args|
      checkouts << caller_locations(1, 1).first if measuring
      checkout.call(*args)
    end
    events = capture_notifications(/\A(?:sql\.(?:active_record|qsql)|instantiation\.active_record)\z/) { request_favourite }
    measuring = false

    expect(checkouts).to be_empty
    expect(events.select { |event| event.name.end_with?('.active_record') }).to be_empty
    labels = events.filter_map { |event| event.payload[:label] }
    expect(labels).to include(
      'NativeApiAuthQueries::RequestToken', 'NativeApiAuthQueries::StatusCreateOwner', 'NativeApiAuthQueries::TrackLastUse',
      'NativeApiAuthQueries::FindEveryone', 'NativeApiAuthQueries::InsertEveryone',
      'FavouriteQueries::WriteRoot', 'FavouriteQueries::ShowAuthor', 'FavouriteQueries::ShowBlocked',
      'FavouriteQueries::WritePolicy', 'FavouriteQueries::FindStandalone',
      'FavouriteQueries::Insert', 'FavouriteQueries::ChangeStat', 'FavouriteQueries::TrendQuoteExists',
      'FavouriteQueries::WriteRenderInputs', 'NativeTimelineRelationshipQueries::StatusFlags'
    )
    expect(labels.grep(/NativeApiAuthQueries::(?:RequestToken|Discriminator|Lookup|StatusCreateOwner)\z/)).to eq(
      %w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner)
    )
    expect(ar_pool.active_connection?).to be_falsey
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: true, favourites_count: 1, filtered: [a_hash_including(keyword_matches: ['filtered'])])
  ensure
    measuring = false
    UserRole.upsert(everyone) if everyone
  end

  it 'renders a duplicate without AR events, checkouts or another insertion', :aggregate_failures do
    request_favourite
    expect(response).to have_http_status(:ok)
    fresh = response_snapshot
    expect(FavouriteQueries::Insert).not_to receive(:call)
    expect(FavouriteQueries::TrendQuoteExists).not_to receive(:call)
    expect(FavouriteQueries::WriteRenderInputs).to receive(:call).once.and_call_original
    pool = ApplicationRecord.connection_pool
    checkouts = []
    measuring = true
    allow(pool).to receive(:checkout).and_wrap_original do |checkout, *args|
      checkouts << caller_locations(1, 1).first if measuring
      checkout.call(*args)
    end
    events = capture_notifications(/\A(?:sql|instantiation)\.active_record\z/) { request_favourite }
    measuring = false

    expect(events).to be_empty
    expect(checkouts).to be_empty
    expect(response_snapshot).to eq(fresh)
  ensure
    measuring = false
  end

  it 'agrees with a fresh stock write on the response, bearer tracking, committed queue arguments and Redis effects', :aggregate_failures do
    effects = observe_effects
    allow(FavouriteQueries::Insert).to receive(:call).and_call_original
    allow(FavouriteQueries::WriteRenderInputs).to receive(:call).and_call_original

    freeze_time do
      redis.del(activity_key, trend_key)
      request_favourite
      entry = FavouriteRepository.find(account_id: user.account_id, status_id: status.id)
      expect(response).to have_http_status(:ok)
      expect(effects).to eq([[:fasp, status.id, 'favourite', 1], [:trends, status.id],
                             [:notification, status.account_id, entry.id, 'Favourite', 'favourite'], [:activity]])
      expect(Fasp::AnnounceTrendWorker).to have_enqueued_sidekiq_job(status.id, 'favourite').once
      expect(LocalNotificationWorker).to have_enqueued_sidekiq_job(status.account_id, entry.id, 'Favourite', 'favourite').once
      expect(redis.smembers(trend_key)).to eq([status.id.to_s])
      expect(redis.get(activity_key).to_i).to eq(1)
      native = response_snapshot
      native_tracking = token.reload.attributes.slice('last_used_at', 'last_used_ip')
      expect(native_tracking.values).to all(be_present)

      request_favourite
      expect(response_snapshot).to eq(native)
      expect(effects.map(&:first)).to eq(%i(fasp trends notification activity))
      expect(FavouriteQueries::Insert).to have_received(:call).once
      expect(FavouriteQueries::WriteRenderInputs).to have_received(:call).twice

      FavouriteRepository.destroy(entry, status: status)
      token.update_columns(last_used_at: nil, last_used_ip: nil)
      redis.del(activity_key, trend_key)
      effects.clear
      request_favourite(native: false)
      stock_entry = FavouriteRepository.find(account_id: user.account_id, status_id: status.id)

      expect(response_snapshot).to eq(native)
      expect(token.reload.attributes.slice('last_used_at', 'last_used_ip')).to eq(native_tracking)
      expect(effects).to eq([[:fasp, status.id, 'favourite', 1], [:trends, status.id],
                             [:notification, status.account_id, stock_entry.id, 'Favourite', 'favourite'], [:activity]])
      expect(redis.smembers(trend_key)).to eq([status.id.to_s])
      expect(redis.get(activity_key).to_i).to eq(1)
    end
  end

  it 'renders live flags and counters when the favourite is removed after the write effects', :aggregate_failures do
    allow(FavouriteQueries::WriteRenderInputs).to receive(:call).and_call_original
    expect(ActivityTracker).to receive(:increment).with('activity:interactions').and_wrap_original do |increment, key|
      increment.call(key)
      ApplicationRecord.with_connection(prevent_permanent_checkout: true) do
        favourite = FavouriteRepository.find(account_id: user.account_id, status_id: status.id)
        FavouriteRepository.destroy(favourite, status: status)
      end
    end

    request_favourite

    expect(FavouriteQueries::WriteRenderInputs).to have_received(:call).once
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: false, favourites_count: 0)
  end

  it 'renders current flags if the existing favourite is removed after the duplicate lookup', :aggregate_failures do
    request_favourite
    expect(response).to have_http_status(:ok)
    expect(FavouriteRepository).to receive(:find_or_create_standalone!).once.and_wrap_original do |find, **args|
      find.call(**args).tap do |entry, created|
        expect(created).to be(false)
        FavouriteRepository.destroy(entry, status: args.fetch(:status))
        ApplicationRecord.connection_pool.release_connection
      end
    end
    expect(FavouriteQueries::WriteRenderInputs).to receive(:call).once.and_call_original
    expect(FavouriteQueries::Insert).not_to receive(:call)
    expect(LocalNotificationWorker).not_to receive(:perform_async)

    request_favourite

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: false, favourites_count: 0)
  end

  it 'renders the different author’s preferences, role, and follower policies from the authorized public target', :aggregate_failures do
    role = Fabricate(:user_role, highlighted: true)
    status.account.user.update!(role: role, settings_attributes: { 'show_application' => false, 'noindex' => true })
    status.account.update!(locked: true, discoverable: true)
    user.account.follow!(status.account)
    status.update!(application: Fabricate(:application), quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:followers] << 16)
    expect(FavouriteQueries::WriteRenderInputs).to receive(:call).once.and_call_original

    request_favourite

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).not_to have_key(:application)
    expect(response.parsed_body).not_to have_key(:pinned)
    expect(response.parsed_body).to include(
      visibility: 'public', quote_approval: a_hash_including(current_user: 'automatic'),
      account: a_hash_including(id: status.account_id.to_s, noindex: true, roles: [a_hash_including(id: role.id.to_s)],
                                feature_approval: a_hash_including(current_user: 'automatic'))
    )
  end

  it 'runs show before checking scope and leaves private visibility on the exact controller path', :aggregate_failures do
    allow(FavouriteQueries::WriteRoot).to receive(:call).and_call_original
    expect(HomeTimelineDatabase).not_to receive(:with_favourite_creation_writer)
    status.account.block!(user.account)
    token.update!(scopes: 'read')

    request_favourite
    expect(response).to have_http_status(:not_found)
    hidden = response_snapshot
    expect(FavouriteQueries::WriteRoot).to have_received(:call).once

    status.account.unblock!(user.account)
    request_favourite
    expect(response).to have_http_status(:forbidden)

    status.update_column(:visibility, :private)
    request_favourite
    expect(response_snapshot).to eq(hidden)
  end

  context 'with the default one-read status lookup' do
    before { token.update!(last_used_at: Time.current) }

    it 'returns the stock 404 for a missing ID with no second status read', :aggregate_failures do
      missing = (2**63) - 1
      url = "/api/v1/statuses/#{missing}/favourite"
      request_favourite(native: false, url:)
      expect(response).to have_http_status(:not_found)
      stock = response_snapshot
      expect(Status).not_to receive(:find)
      expect(FavouriteRepository).not_to receive(:create!)

      reads = favourite_reads { request_default_favourite(url:) }

      expect(response_snapshot).to eq(stock)
      expect(reads).to eq(%w(FavouriteQueries::WriteRoot))
    end

    it 'uses stock policy and the stock writer for a private status visible to its owner', :aggregate_failures do
      private_status = Fabricate(:status, account: user.account, visibility: :private)
      expect(Status).not_to receive(:find)
      expect(HomeTimelineDatabase).not_to receive(:with_favourite_creation_writer)
      expect(FavouriteRepository).to receive(:create!).with(account: user.account, status: private_status).once.and_call_original

      reads = favourite_reads { request_default_favourite(url: "/api/v1/statuses/#{private_status.id}/favourite") }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(id: private_status.id.to_s, favourited: true)
      expect(reads).to include('FavouriteQueries::WriteRoot')
      expect(reads).not_to include('FavouriteQueries::ShowAuthor', 'FavouriteQueries::FindStandalone', 'FavouriteQueries::WriteRenderInputs')
      expect(FavouriteRepository.count_for(private_status.id)).to eq(1)
    end

    it 'preserves the silent-mention exclusion for a public target', :aggregate_failures do
      Fabricate(:mention, account: user.account, status: status, silent: true)
      expect(Status).not_to receive(:find)
      expect(HomeTimelineDatabase).not_to receive(:with_favourite_creation_writer)
      expect(FavouriteRepository).to receive(:create!).with(account: user.account, status: status).once.and_call_original

      reads = favourite_reads { request_default_favourite }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(favourited: true, mentions: [])
      expect(reads).to include('FavouriteQueries::WriteRoot')
      expect(reads).not_to include('FavouriteQueries::ShowAuthor', 'FavouriteQueries::FindStandalone', 'FavouriteQueries::WriteRenderInputs')
    end

    it 'matches stock when a discarded target is restored after the lookup', :aggregate_failures do
      discarded_at = Time.current
      status.update_column(:deleted_at, discarded_at)
      id = status.id
      after_stock_and_native_status_reads { Status.unscoped.where(id:).update_all(deleted_at: nil) }
      expect(FavouriteRepository).not_to receive(:create!)
      expect(HomeTimelineDatabase).not_to receive(:with_favourite_creation_writer)

      request_favourite(native: false)
      expect(response).to have_http_status(:not_found)
      stock = response_snapshot
      expect(Status.exists?(id)).to be(true)
      status.update_column(:deleted_at, discarded_at)

      reads = favourite_reads { request_default_favourite }

      expect(response_snapshot).to eq(stock)
      expect(reads).to eq(%w(FavouriteQueries::WriteRoot))
      expect(Status.exists?(id)).to be(true)
      expect(FavouriteRepository.count_for(id)).to eq(0)
    end

    it 'matches stock when a concealed target is made public after the lookup', :aggregate_failures do
      status.update_column(:visibility, :private)
      id = status.id
      after_stock_and_native_status_reads { Status.where(id:).update_all(visibility: :public) }
      expect(FavouriteRepository).not_to receive(:create!)
      expect(HomeTimelineDatabase).not_to receive(:with_favourite_creation_writer)

      request_favourite(native: false)
      expect(response).to have_http_status(:not_found)
      stock = response_snapshot
      expect(status.reload).to be_public_visibility
      status.update_column(:visibility, :private)

      reads = favourite_reads { request_default_favourite }

      expect(response_snapshot).to eq(stock)
      expect(reads).to eq(%w(FavouriteQueries::WriteRoot))
      expect(status.reload).to be_public_visibility
      expect(FavouriteRepository.count_for(id)).to eq(0)
    end

    it 'matches stock when a public target is concealed after the lookup', :aggregate_failures do
      token.update!(scopes: 'read')
      id = status.id
      after_stock_and_native_status_reads { Status.where(id:).update_all(visibility: :private) }
      expect(FavouriteRepository).not_to receive(:create!)
      expect(HomeTimelineDatabase).not_to receive(:with_favourite_creation_writer)

      request_favourite(native: false)
      expect(response).to have_http_status(:forbidden)
      stock = response_snapshot
      expect(status.reload).to be_private_visibility
      status.update_column(:visibility, :public)

      reads = favourite_reads { request_default_favourite }

      expect(response_snapshot).to eq(stock)
      expect(reads).to eq(%w(FavouriteQueries::WriteRoot FavouriteQueries::ShowAuthor FavouriteQueries::ShowBlocked))
      expect(status.reload).to be_private_visibility
      expect(FavouriteRepository.count_for(id)).to eq(0)
    end

    it 'matches stock when the author blocks the viewer after the author read', :aggregate_failures do
      token.update!(scopes: 'read')
      link = { account_id: status.account_id, target_account_id: user.account_id }
      insert_block = -> { Block.insert!(link, returning: %w(id)).rows.size }
      allow(Status).to receive(:find).and_call_original
      expect(Status).to receive(:find).with(status.id.to_s).once.and_wrap_original do |find, id|
        find.call(id).tap do |target|
          allow(target.association(:account)).to receive(:load_target).and_wrap_original do |load|
            load.call.tap { commit_status_read_change(&insert_block) }
          end
        end
      end
      expect(FavouriteQueries::ShowAuthor).to receive(:call).once.and_wrap_original do |read, db, **binds|
        read.call(db, **binds).tap { commit_status_read_change(&insert_block) }
      end
      expect(FavouriteRepository).not_to receive(:create!)

      request_favourite(native: false)
      expect(response).to have_http_status(:not_found)
      stock = response_snapshot
      expect(Block.where(link).delete_all).to eq(1)

      reads = favourite_reads { request_default_favourite }

      expect(response_snapshot).to eq(stock)
      expect(reads).to eq(%w(FavouriteQueries::WriteRoot FavouriteQueries::ShowAuthor FavouriteQueries::ShowBlocked))
      expect(FavouriteRepository.count_for(status.id)).to eq(0)
    end

    it 'keeps a scoped status lookup on Rails', :aggregate_failures do
      expect(FavouriteQueries::WriteRoot).not_to receive(:call)
      expect(Status).to receive(:find).with(status.id.to_s).once.and_call_original

      Status.where.not(id: status.id).scoping { request_default_favourite }

      expect(response).to have_http_status(:not_found)
      expect(FavouriteRepository.count_for(status.id)).to eq(0)
    end

    it 'keeps a status lookup on Rails if the request cache has been populated', :aggregate_failures do
      token.update!(scopes: 'read')
      id = status.id
      expect(NativeApiAuth).to receive(:request_owner).once.and_wrap_original do |read, bearer, **options|
        read.call(bearer, **options).tap do
          Status.with_connection(prevent_permanent_checkout: true) { Status.where(id:).pick(:id) }
        end
      end
      expect(FavouriteQueries::WriteRoot).not_to receive(:call)
      expect(Status).to receive(:find).with(id.to_s).once.and_call_original

      request_default_favourite

      expect(response).to have_http_status(:forbidden)
      expect(FavouriteRepository.count_for(id)).to eq(0)
    end

    it 'falls back to the stock lookup if the direct reader cannot return a result', :aggregate_failures do
      token.update!(scopes: 'read')
      allow(HomeTimelineDatabase).to receive(:read_status_creation).and_call_original
      expect(HomeTimelineDatabase).to receive(:read_status_creation).with(Status).once.and_return(nil)
      expect(Status).to receive(:find).with(status.id.to_s).once.and_call_original
      expect(FavouriteQueries::WriteRoot).not_to receive(:call)

      request_default_favourite

      expect(response).to have_http_status(:forbidden)
      expect(FavouriteRepository.count_for(status.id)).to eq(0)
    end
  end

  it 'checks the viewer block before looking up even an existing favourite', :aggregate_failures do
    Fabricate(:favourite, account: user.account, status: status)
    user.account.block!(status.account)
    expect(FavouriteQueries::WritePolicy).to receive(:call).once.and_call_original
    expect(FavouriteQueries::FindStandalone).not_to receive(:call)

    request_favourite

    expect(response).to have_http_status(:forbidden)
    expect(FavouriteRepository.count_for(status.id)).to eq(1)
  end

  it 'reads viewerless status and author in order after the shared token read, preserving policy and denial order', :aggregate_failures do
    token.update!(resource_owner_id: nil, last_used_at: Time.current)
    private_status = Fabricate(:status, visibility: :private)
    missing = (2**63) - 1
    expect(HomeTimelineDatabase).not_to receive(:with_favourite_creation_writer)
    statuses = { status.id => [401, 422], private_status.id => [404, 404], missing => [404, 404] }
    credentials = [{ 'Authorization' => 'Bearer unknown-favourite-credential' }, headers]

    statuses.each do |id, outcomes|
      url = "/api/v1/statuses/#{id}/favourite"
      credentials.zip(outcomes).each do |request_headers, expected|
        ApplicationRecord.connection_pool.release_connection
        post url, headers: request_headers
        expect(response.status).to eq(expected)
        stock = response_snapshot + [response.headers['WWW-Authenticate']]

        ApplicationRecord.connection_pool.release_connection
        labels = capture_notifications('sql.qsql') { post url, headers: request_headers.merge('X-Qsql-Write' => '1') }.filter_map { |event| event.payload[:label] }
        expect(response_snapshot + [response.headers['WWW-Authenticate']]).to eq(stock)
        queries = %w(NativeApiAuthQueries::RequestToken FavouriteQueries::ViewerlessShow)
        queries << 'FavouriteQueries::ShowAuthor' unless id == missing
        expect(labels.grep(/NativeApiAuthQueries|FavouriteQueries/)).to eq(queries)
      end
    end
  end

  it 'observes author suspension at the stock policy boundary after loading the status', :aggregate_failures do
    token.update!(last_used_at: Time.current)
    author = status.account
    author_id = author.id
    suspended_at = Time.current
    suspend_author = -> { commit_status_read_change { Account.where(id: author_id).update_all(suspended_at:) } }

    allow(Status).to receive(:find).and_call_original
    allow(Status).to receive(:find).with(status.id.to_s).and_wrap_original do |find, id|
      find.call(id).tap { suspend_author.call }
    end
    [FavouriteQueries::WriteRoot, FavouriteQueries::ViewerlessShow].each do |query|
      allow(query).to receive(:call).and_wrap_original do |read, db, **binds|
        read.call(db, **binds).tap { suspend_author.call }
      end
    end
    expect(HomeTimelineDatabase).not_to receive(:with_favourite_creation_writer)

    [
      [user.id, :public, %w(FavouriteQueries::WriteRoot FavouriteQueries::ShowAuthor)],
      [nil, :public, %w(FavouriteQueries::ViewerlessShow FavouriteQueries::ShowAuthor)],
      [user.id, :unlisted, %w(FavouriteQueries::WriteRoot)],
    ].each do |owner_id, visibility, expected_reads|
      token.update!(resource_owner_id: owner_id)
      status.update_column(:visibility, visibility)
      request_favourite(native: false)
      expect(response).to have_http_status(:not_found)
      stock = response_snapshot
      expect(author.reload).to be_suspended
      author.update_column(:suspended_at, nil)

      reads = favourite_reads { request_default_favourite }

      expect(reads).to eq(expected_reads)
      expect(response_snapshot).to eq(stock)
      expect(FavouriteRepository.count_for(status.id)).to eq(0)
      expect(author.reload).to be_suspended
      author.update_column(:suspended_at, nil)
    end
  end

  it 'leaves a credential-free request out of the typed auth and write path', :aggregate_failures do
    expect(HomeTimelineDatabase).not_to receive(:favourite_creation_writer_available?)
    expect(NativeApiAuth).not_to receive(:capture_request_token)
    expect(NativeApiAuth).not_to receive(:discriminator)
    expect(NativeApiAuth).not_to receive(:lookup)
    expect(HomeTimelineDatabase).not_to receive(:with_favourite_creation_writer)
    ApplicationRecord.connection_pool.release_connection

    post path, headers: { 'X-Qsql-Write' => '1' }

    expect(response).to have_http_status(:unauthorized)
    expect(FavouriteRepository.count_for(status.id)).to eq(0)
  end

  it 'uses the cached bearer until the next request when another connection revokes it', :aggregate_failures do
    token.update!(last_used_at: Time.current)
    id = token.id
    at = Time.current
    interpose_after_throttle { Doorkeeper::AccessToken.where(id:).update_all(revoked_at: at) }

    request_favourite

    expect(@interposed).to be(true)
    expect(response).to have_http_status(:ok)
    expect(FavouriteRepository.count_for(status.id)).to eq(1)

    request_favourite

    expect(response).to have_http_status(:unauthorized)
    expect(FavouriteRepository.count_for(status.id)).to eq(1)
  end

  it 'observes a token write that clears the same request cache', :aggregate_failures do
    id = token.id
    at = Time.current
    interpose_after_throttle(separate_connection: false) { Doorkeeper::AccessToken.where(id:).update_all(revoked_at: at) }
    expect(FavouriteQueries::WriteRoot).not_to receive(:call)

    request_favourite

    expect(@interposed).to be(true)
    expect(response).to have_http_status(:unauthorized)
    expect(FavouriteRepository.count_for(status.id)).to eq(0)
  end

  it 'reads the owner after throttling and sees a committed suspension', :aggregate_failures do
    account_id = user.account_id
    at = Time.current
    interpose_after_throttle { Account.where(id: account_id).update_all(suspended_at: at) }
    expect(FavouriteQueries::WriteRoot).not_to receive(:call)

    request_favourite

    expect(@interposed).to be(true)
    expect(response).to have_http_status(:forbidden)
    expect(FavouriteRepository.count_for(status.id)).to eq(0)
  end

  it 'does not reuse a captured token when controller credential extraction differs', :aggregate_failures do
    allow(NativeApiAuth).to receive(:capture_request_token).and_wrap_original do |capture, request, credential, **options|
      capture.call(request, credential, **options).tap do
        request.set_header('HTTP_AUTHORIZATION', 'Bearer different-favourite-credential')
      end
    end
    expect(FavouriteQueries::WriteRoot).not_to receive(:call)

    request_favourite

    expect(response).to have_http_status(:unauthorized)
    expect(FavouriteRepository.count_for(status.id)).to eq(0)
  end

  it 'does not snapshot a token lookup under a model scope', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)
    expect(FavouriteQueries::WriteRoot).not_to receive(:call)

    Doorkeeper::AccessToken.where.not(id: token.id).scoping { request_favourite }

    expect(response).to have_http_status(:unauthorized)
    expect(FavouriteRepository.count_for(status.id)).to eq(0)
  end

  it 'does not snapshot a different route or a noncanonical favourite request', :aggregate_failures do
    token.update!(scopes: 'read')
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)
    expect(FavouriteQueries::WriteRoot).not_to receive(:call)
    headers_with_opt_in = headers.merge('X-Qsql-Write' => '1')
    ApplicationRecord.connection_pool.release_connection

    post "#{path}/", headers: headers_with_opt_in
    post path.sub('/statuses/', '/statuses//'), headers: headers_with_opt_in
    post "#{path}.json", headers: headers_with_opt_in
    post "#{path}?access_token=another-credential", headers: headers_with_opt_in
    post path, params: { access_token: 'another-credential' }, headers: headers_with_opt_in
    post path, headers: headers_with_opt_in.merge('HTTP_COOKIE' => 'unrelated=1')
    post path.sub('/favourite', '/unfavourite'), headers: headers_with_opt_in

    expect(FavouriteRepository.count_for(status.id)).to eq(0)
  end

  it 'uses the guarded hybrid without an opt-in header by default', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).once.and_call_original
    expect(FavouriteQueries::WriteRenderInputs).to receive(:call).once.and_call_original

    ClimateControl.modify(QSQL_FAVOURITE_CREATE_ZERO_AR_EXPERIMENT: nil) { request_favourite(native: false) }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: true, favourites_count: 1)
  end

  it 'honors the default-off override even with the opt-in header', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)
    expect(HomeTimelineDatabase).not_to receive(:with_favourite_creation_writer)

    ClimateControl.modify(QSQL_FAVOURITE_CREATE_ZERO_AR_EXPERIMENT: '0') { request_favourite }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: true, favourites_count: 1)
  end

  it 'does not fall back or replay effects after a lost commit acknowledgement', :aggregate_failures do
    effects = observe_effects
    expect(FavouriteRepository).not_to receive(:create!)
    allow(FavouriteQueries::WriteRenderInputs).to receive(:call).and_call_original
    expect(HomeTimelineDatabase).to receive(:with_favourite_creation_writer).twice.and_wrap_original do |writer, &write|
      writer.call do |db|
        allow(db).to receive(:transaction).and_wrap_original do |transaction, &operation|
          transaction.call(&operation)
          raise PG::ConnectionBad, 'lost commit acknowledgement'
        end
        write.call(db)
      end
    end

    expect { request_favourite }.to raise_error(PG::ConnectionBad, 'lost commit acknowledgement')
    expect(FavouriteRepository.count_for(status.id)).to eq(1)
    expect(FavouriteQueries::WriteRenderInputs).not_to have_received(:call)
    request_favourite

    expect(FavouriteQueries::WriteRenderInputs).to have_received(:call).once
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: true, favourites_count: 1)
    expect(effects).to be_empty
  end

  it 'does not retry after an external effect raises', :aggregate_failures do
    expect(FavouriteRepository).not_to receive(:create!)
    allow(FavouriteQueries::WriteRenderInputs).to receive(:call).and_call_original
    expect(ActivityTracker).not_to receive(:increment).with('activity:interactions')
    expect(LocalNotificationWorker).to receive(:perform_async).once.and_wrap_original do |enqueue, *args|
      enqueue.call(*args)
      raise 'lost queue acknowledgement'
    end

    expect { request_favourite }.to raise_error(RuntimeError, 'lost queue acknowledgement')
    expect(FavouriteRepository.count_for(status.id)).to eq(1)
    expect(FavouriteQueries::WriteRenderInputs).not_to have_received(:call)
    request_favourite

    expect(FavouriteQueries::WriteRenderInputs).to have_received(:call).once
    expect(response).to have_http_status(:ok)
  end

  def interpose_after_throttle(separate_connection: true, &mutation)
    key = "throttle_per_token_api:#{token.id}"
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, discriminator, period|
      count.call(discriminator, period).tap do
        next if discriminator != key || @interposed

        update = -> { ApplicationRecord.with_connection(prevent_permanent_checkout: true, &mutation) }
        updated = separate_connection ? Thread.new(&update).value : update.call
        raise 'interposed change did not update the test record' unless updated == 1

        @interposed = true
      end
    end
  end

  def after_stock_and_native_status_reads(&mutation)
    allow(Status).to receive(:find).and_call_original
    expect(Status).to receive(:find).with(status.id.to_s).once.and_wrap_original do |find, id|
      find.call(id)
    ensure
      # The stock read may itself raise RecordNotFound (a discarded row).
      commit_status_read_change(&mutation)
    end
    expect(FavouriteQueries::WriteRoot).to receive(:call).once.and_wrap_original do |read, db, **binds|
      read.call(db, **binds).tap { commit_status_read_change(&mutation) }
    end
  end

  def commit_status_read_change(&mutation)
    updated = Thread.new do
      ApplicationRecord.with_connection(prevent_permanent_checkout: true) { mutation.call }
    end.value
    raise 'interposed change did not update the test record' unless updated == 1
  end

  def favourite_reads(&block)
    capture_notifications('sql.qsql', &block).filter_map { |event| event.payload[:label] }.grep(/\AFavouriteQueries::/)
  end

  def request_default_favourite(url: path)
    ClimateControl.modify(QSQL_FAVOURITE_CREATE_ZERO_AR_EXPERIMENT: nil) { request_favourite(native: false, url:) }
  end

  def request_favourite(native: true, url: path)
    ApplicationRecord.connection_pool.release_connection
    post url, headers: native ? headers.merge('X-Qsql-Write' => '1') : headers
  end

  def response_snapshot
    [response.status, response.body, response.headers.slice('Content-Type', 'Cache-Control', 'Vary')]
  end

  def observe_effects
    effects = []
    allow(Mastodon::Feature).to receive(:fasp_enabled?).and_return(true)
    allow(Fasp::AnnounceTrendWorker).to receive(:perform_async).and_wrap_original do |enqueue, status_id, source|
      # Read on another lease, so a still-uncommitted writer cannot satisfy this.
      count = HomeTimelineDatabase.with { |db| FavouriteQueries::Count.call(db, status_id: status_id) }
      effects << [:fasp, status_id, source, count]
      enqueue.call(status_id, source)
    end
    allow(Trends.statuses).to receive(:register).and_wrap_original do |register, target, &quote_reader|
      effects << [:trends, target.id]
      register.call(target, &quote_reader)
    end
    allow(LocalNotificationWorker).to receive(:perform_async).and_wrap_original do |enqueue, *args|
      effects << [:notification, *args]
      enqueue.call(*args)
    end
    allow(ActivityTracker).to receive(:increment).and_wrap_original do |increment, key|
      effects << [:activity] if key == 'activity:interactions'
      increment.call(key)
    end
    effects
  end
end
