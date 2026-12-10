# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Standalone follow persistence', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:follows'

  let!(:user) { Fabricate(:user) }
  let!(:target) { Fabricate(:account) }
  let(:actor) { user.account }

  around do |example|
    pools = HomeTimelineDatabase.instance_variable_get(:@pools)
    writer_config = HomeTimelineDatabase.instance_variable_get(:@writer_config)
    config = ApplicationRecord.connection_pool.db_config
    pool = HomeTimelineDatabase.send(:build_pool, config, Rails.application.config.qsql)
    HomeTimelineDatabase.instance_variable_set(:@writer_config, config)
    HomeTimelineDatabase.instance_variable_set(:@pools, { writing: pool, reading: pool }.freeze)
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1', QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT: '1', QSQL_FOLLOW_READ_EXPERIMENT: nil) { example.run }
  ensure
    HomeTimelineDatabase.instance_variable_set(:@pools, pools)
    HomeTimelineDatabase.instance_variable_set(:@writer_config, writer_config)
    pool&.disconnect!
  end

  before do
    allow(LocalNotificationWorker).to receive(:perform_async)
    allow(MergeWorker).to receive_messages(perform_async: nil, push_bulk: nil)
    allow(HomeTimelineDatabase).to receive(:with_follow_creation_writer).and_call_original
    allow(Rails.cache).to receive(:delete).and_call_original
    token
  end

  context 'with both the standalone writer and the canonical follow read diagnostic' do
    around do |example|
      ClimateControl.modify(QSQL_FOLLOW_READ_EXPERIMENT: '1') { example.run }
    end

    before { UserRole.everyone }

    it 'leaves bearer-free requests on stock before checking the follow path' do
      expect(NativeApiAuth).not_to receive(:account_relationships_connection?)
      expect(NativeApiAuth).not_to receive(:discriminator)
      expect(NativeApiAuth).not_to receive(:lookup)
      expect(HomeTimelineDatabase).not_to receive(:with_follow_creation_writer)

      post "/api/v1/accounts/#{target.id}/follow", headers: { 'X-Qsql-Write' => '1' }

      expect(response).to have_http_status(:unauthorized)
    end

    it 'reads a missing or ownerless bearer once without loading an owner or target', :aggregate_failures do
      token.update!(resource_owner_id: nil, last_used_at: Time.current)
      unknown = boundary_sql { request_follow(extra_headers: { 'Authorization' => 'Bearer missing-follow-token' }) }

      expect(response).to have_http_status(:unauthorized)
      expect(bearer_read_labels(unknown)).to eq(['NativeApiAuthQueries::RequestToken'])
      expect(boundary_labels(unknown)).to be_empty

      ownerless = boundary_sql { request_follow }

      expect(response).to have_http_status(:unprocessable_content)
      expect(bearer_read_labels(ownerless)).to eq(['NativeApiAuthQueries::RequestToken'])
      expect(boundary_labels(ownerless)).to be_empty
      expect(HomeTimelineDatabase).not_to have_received(:with_follow_creation_writer)
      expect_no_service_queues
    end

    it 'memoizes a validated miss within one request and sees the same bearer on the next request', :aggregate_failures do
      credential = "missing-follow-token-#{token.id}"
      authorization = { 'Authorization' => "Bearer #{credential}" }
      controller_checks = 0
      allow(NativeApiAuth).to receive(:account_follow_request?).and_wrap_original do |check, request|
        controller_checks += 1 if request.is_a?(ActionDispatch::Request)
        check.call(request)
      end
      allow(NativeApiAuth::Lookup).to receive(:new).and_call_original
      expect(NativeApiAuth::Lookup).not_to receive(:new).with(nil, any_args)

      first = boundary_sql { request_follow(extra_headers: authorization) }

      expect(response).to have_http_status(:unauthorized)
      expect(bearer_read_labels(first)).to eq(['NativeApiAuthQueries::RequestToken'])
      expect(controller_checks).to eq(1)

      token.update!(token: credential, last_used_at: Time.current)
      second = boundary_sql { request_follow(extra_headers: authorization) }

      expect(response).to have_http_status(:ok)
      expect(bearer_read_labels(second)).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner))
      expect(actor.active_relationships.sole.target_account_id).to eq(target.id)
    end

    it 'does not memoize a miss if a request-side write invalidates its marker before the controller', :aggregate_failures do
      credential = 'new-follow-token'
      token.update!(last_used_at: Time.current)
      id = token.id
      allow(NativeApiAuth).to receive(:capture_request_token).and_wrap_original do |capture, rack_request, bearer|
        capture.call(rack_request, bearer).tap do |snapshot|
          next unless bearer == credential && snapshot&.missing?

          Doorkeeper::AccessToken.where(id:).update_all(token: credential)
        end
      end

      events = boundary_sql { request_follow(extra_headers: { 'Authorization' => "Bearer #{credential}" }) }

      expect(response).to have_http_status(:ok)
      expect(bearer_read_labels(events)).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::Lookup))
      expect(actor.active_relationships.sole.target_account_id).to eq(target.id)
    end

    it 'reads an owner suspension committed between throttling and the controller', :aggregate_failures do
      token.update!(last_used_at: Time.current)
      id = actor.id
      interpose_after_throttle do
        on_separate_database_connection(Account) { Account.where(id:).update_all(suspended_at: Time.current) }
      end

      events = boundary_sql { request_follow }

      expect(response).to have_http_status(:forbidden)
      expect(bearer_read_labels(events)).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner))
      expect(boundary_labels(events)).to be_empty
      expect(actor.active_relationships).to be_empty
      expect_no_service_queues
    end

    it 'rereads the bearer after a request-side write invalidates the cache marker', :aggregate_failures do
      token.update!(last_used_at: Time.current)
      id = token.id
      interpose_after_throttle { Doorkeeper::AccessToken.where(id:).update_all(revoked_at: Time.current) }

      events = boundary_sql { request_follow }

      expect(response).to have_http_status(:unauthorized)
      expect(bearer_read_labels(events)).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::Lookup))
      expect(boundary_labels(events)).to be_empty
      expect(actor.active_relationships).to be_empty
      expect_no_service_queues
    end

    it 'tracks overdue last use before loading the fresh target and its user', :aggregate_failures do
      freeze_time do
        token.update!(last_used_at: 25.hours.ago, last_used_ip: '192.0.2.10')
        events = boundary_sql { request_follow(params: { notify: true }, extra_headers: { 'REMOTE_ADDR' => '2001:db8::21' }) }

        expect(bearer_read_labels(events)).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner))
        expect(boundary_labels(events)).to eq(%w(NativeApiAuthQueries::TrackLastUse NativeFollowReadQueries::Target))
        order = %w(
          NativeFollowReadQueries::Blocking NativeFollowReadQueries::Blocking NativeFollowReadQueries::DomainBlockingLocal
          HomeStatusPageQueries::Follows FollowRequestQueries::Exists NativeFollowReadQueries::FollowingAnyone
          NativeFollowReadQueries::FindPair NativeFollowReadQueries::FindAccountStat NativeFollowReadQueries::ValidatePair
          NativeGraphWriteQueries::InsertFollow
        )
        expect(events.filter_map { |event| event.payload[:label] }.select { |label| order.include?(label) }).to eq(order)
        expect(events.map { |event| event.payload[:name] }).to_not include('Block Exists?', 'AccountDomainBlock Exists?', 'AccountDomainBlock Pluck', 'Follow Load', 'AccountStat Load', 'Follow Exists?')
        expect(HomeFeed.new(actor)).to be_regenerating
        expect(stock_target_lookup(events)).to be_empty
        expect(events.select { |event| event.name == 'sql.active_record' }.map { |event| event.payload[:sql] })
          .to_not include(a_string_matching(/\bUPDATE "oauth_access_tokens"/), a_string_matching(/\bFROM "users".*"users"\."account_id"/))
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include(following: true, notifying: true, requested: false)
        expect(token.reload).to have_attributes(last_used_at: Time.current, last_used_ip: IPAddr.new('2001:db8::21'))
        expect(actor.active_relationships.sole.target_account_id).to eq(target.id)
        expect(HomeTimelineDatabase).to have_received(:with_follow_creation_writer).once
      end
    end

    it 'stops after the target blocks the actor, without querying later policy slots', :aggregate_failures do
      target.block!(actor)
      expect(NativeFollowReadQueries::Blocking).to receive(:call).with(anything, account_id: target.id, target_account_id: actor.id).once.and_call_original

      events = boundary_sql { request_follow }

      expect(policy_labels(events)).to eq(['NativeFollowReadQueries::Blocking'])
      expect(response).to have_http_status(:forbidden)
      expect(actor.active_relationships).to be_empty
      expect_no_service_queues
    end

    it 'checks the actor block in the opposite direction before the domain check', :aggregate_failures do
      actor.block!(target)
      expect(NativeFollowReadQueries::Blocking).to receive(:call).with(anything, account_id: target.id, target_account_id: actor.id).once.ordered.and_call_original
      expect(NativeFollowReadQueries::Blocking).to receive(:call).with(anything, account_id: actor.id, target_account_id: target.id).once.ordered.and_call_original

      events = boundary_sql { request_follow }

      expect(policy_labels(events)).to eq(%w(NativeFollowReadQueries::Blocking NativeFollowReadQueries::Blocking))
      expect(response).to have_http_status(:forbidden)
      expect(actor.active_relationships).to be_empty
      expect_no_service_queues
    end

    it 'does not mark the home feed partial when the actor already follows someone else', :aggregate_failures do
      actor.follow!(Fabricate(:account))

      events = boundary_sql { request_follow }

      expect(response).to have_http_status(:ok)
      expect(policy_labels(events)).to include('NativeFollowReadQueries::FollowingAnyone')
      expect(HomeFeed.new(actor)).to_not be_regenerating
      expect(actor.active_relationships.exists?(target_account: target)).to be(true)
    end

    it 'uses a stock cached policy result without running a direct query', :aggregate_failures do
      ApplicationRecord.connection_pool.release_connection
      Block.cache do
        expect(actor.blocking?(target)).to be(false)

        events = boundary_sql(release_fixture_lease: false) do
          expect(actor.blocking?(target, source: NativeFollowReads)).to be(false)
        end

        expect(policy_labels(events)).to be_empty
        expect(events.find { |event| event.payload[:name] == 'Block Exists?' }.payload[:cached]).to be(true)
      end
    end

    it 'keeps a caller-defined block scope and preloaded domain policy on stock', :aggregate_failures do
      actor.block!(target)
      actor.reload.use_preloaded_relations!(domain_blocking_by_domain: { nil => true })
      events = boundary_sql do
        Block.where.not(target_account_id: target.id).scoping(all_queries: true) do
          expect(actor.blocking?(target, source: NativeFollowReads)).to be(false)
        end
        expect(actor.domain_blocking?(nil, source: NativeFollowReads)).to be(true)
      end

      expect(policy_labels(events)).to be_empty
      expect(actor.blocking?(target)).to be(true)
    end

    it 'reads follow policy without constructing the unloaded association', :aggregate_failures do
      actor.reload
      expect(actor.association_cached?(:active_relationships)).to be(false)

      events = boundary_sql do
        expect(actor.following?(target, source: NativeFollowReads, standalone: true)).to be(false)
        expect(actor.following_anyone?(source: NativeFollowReads)).to be(false)
        expect(StandaloneFollowWrite.new(actor, target, read_source: NativeFollowReads)).to be_supported
      end

      expect(events.filter_map { |event| event.payload[:label] }).to eq(%w(HomeStatusPageQueries::Follows NativeFollowReadQueries::FollowingAnyone))
      expect(actor.association_cached?(:active_relationships)).to be(false)
    end

    it 'keeps the stock live predicates when the association is already loaded', :aggregate_failures do
      actor.active_relationships.load
      prepare_other_follow(target).call

      events = boundary_sql do
        expect(actor.following?(target, source: NativeFollowReads, standalone: true)).to be(true)
        expect(actor.following_anyone?(source: NativeFollowReads)).to be(true)
        expect(StandaloneFollowWrite.new(actor, target, read_source: NativeFollowReads)).not_to be_supported
      end

      expect(events.filter_map { |event| event.payload[:label] }).to be_empty
      expect(events.count { |event| event.payload[:name] == 'Follow Exists?' }).to eq(2)
    end

    it 'keeps caller Follow scopes on the stock predicates', :aggregate_failures do
      actor.follow!(target)
      actor.reload

      events = boundary_sql do
        Follow.where.not(target_account_id: target.id).scoping(all_queries: true) do
          expect(actor.following?(target, source: NativeFollowReads, standalone: true)).to be(false)
          expect(actor.following_anyone?(source: NativeFollowReads)).to be(false)
        end
      end

      expect(events.filter_map { |event| event.payload[:label] }).to be_empty
      expect(events.count { |event| event.payload[:name] == 'Follow Exists?' }).to eq(2)
    end

    it 'uses the real Rails existence cache when the first pair check is already cached', :aggregate_failures do
      Follow.cache do
        expect(actor.following?(target)).to be(false)
        events = boundary_sql do
          expect(actor.following?(target, source: NativeFollowReads, standalone: true)).to be(false)
        end

        expect(events.filter_map { |event| event.payload[:label] }).not_to include('HomeStatusPageQueries::Follows')
        expect(events.find { |event| event.payload[:name] == 'Follow Exists?' }.payload[:cached]).to be(true)
      end
    end

    it 'uses the real Rails finder cache rather than re-reading the pair on a different connection', :aggregate_failures do
      pair = { target_account: target }
      scope = actor.active_relationships.create_with(notify: true)
      Follow.cache do
        expect(scope.find_by(pair)).to be_nil
        events = boundary_sql do
          expect(NativeFollowReads.find_pair(scope, pair, actor, target) { scope.find_by(pair) }).to be_nil
        end

        expect(events.filter_map { |event| event.payload[:label] }).not_to include('NativeFollowReadQueries::FindPair')
        expect(events.find { |event| event.payload[:name] == 'Follow Load' }.payload[:cached]).to be(true)
      end
    end

    it 'keeps caller finder scopes instead of using an unscoped pair query', :aggregate_failures do
      actor.follow!(target)
      scope = actor.active_relationships.where(notify: true)
      pair = { target_account: target }

      events = boundary_sql do
        expect(NativeFollowReads.find_pair(scope, pair, actor, target) { scope.find_by(pair) }).to be_nil
      end

      expect(events.filter_map { |event| event.payload[:label] }).not_to include('NativeFollowReadQueries::FindPair')
      expect(events.map { |event| event.payload[:name] }).to include('Follow Load')
    end

    it 'finds a winner committed after the service pair check, without validating another create', :aggregate_failures do
      commit_winner = prepare_other_follow(target)
      winner = nil
      expect(HomeStatusPageQueries::Follows).to receive(:call).with(anything, account_id: actor.id, target_account_id: target.id).once.and_wrap_original do |check, db, **binds|
        check.call(db, **binds).tap do |exists|
          expect(exists).to be(false)
          winner = commit_winner.call
        end
      end
      expect(NativeGraphWriteQueries::InsertFollow).not_to receive(:call)

      events = boundary_sql { request_follow(params: { notify: true }) }

      expect(response).to have_http_status(:ok)
      expect(events.filter_map { |event| event.payload[:label] }).to include('NativeFollowReadQueries::FindPair')
      expect(actor.active_relationships.sole).to have_attributes(id: winner, notify: true)
      expect_counts(1)
      expect(follows_remaining).to eq('399')
      expect(HomeTimelineDatabase).not_to have_received(:with_follow_creation_writer)
    end

    it 'reads affected list IDs independently of any earlier empty result', :aggregate_failures do
      list = Lists::List.create!(actor, title: 'Local accounts')
      actor.follow!(target)
      ApplicationRecord.connection_pool.release_connection
      expect(NativeFollowReads.list_ids(actor, target) { raise 'unexpected stock list read' }).to be_empty

      Lists::Membership.create!(list:, account: target)
      ApplicationRecord.connection_pool.release_connection
      expect(NativeFollowReads.list_ids(actor, target) { raise 'unexpected stock list read' }).to eq([list.id])
    end

    it 'reads the live counter inside validation, after URI and the first-feed decision', :aggregate_failures do
      stat = AccountStat.find_or_create_by!(account_id: actor.id)
      allow(ActivityPub::TagManager.instance).to receive(:generate_uri_for).and_wrap_original do |generate, draft|
        generate.call(draft).tap do
          expect(draft.account.association(:account_stat)).not_to be_loaded
          expect(HomeFeed.new(actor)).to be_regenerating
          on_separate_database_connection(AccountStat) do
            AccountStat.where(id: stat.id).update_all(following_count: FollowLimitValidator::LIMIT)
          end
        end
      end
      expect(NativeGraphWriteQueries::InsertFollow).not_to receive(:call)

      events = boundary_sql { request_follow }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body[:error]).to include(I18n.t('users.follow_limit_reached', limit: FollowLimitValidator::LIMIT))
      reads = events.filter_map do |event|
        if event.payload[:label] == 'NativeFollowReadQueries::FindAccountStat'
          :stat
        elsif event.payload[:label] == 'NativeFollowReadQueries::ValidatePair'
          :uniqueness
        end
      end
      expect(reads).to eq(%i(stat uniqueness))
      expect(follows_remaining).to eq('400')
      expect_no_service_queues
    end

    it 'does not build the Rails collection scope for the boot-warmed fresh pair', :aggregate_failures do
      allow(HomeTimelineDatabase).to receive(:follow_metadata_warmed?).and_return(true)
      expect_any_instance_of(ActiveRecord::Associations::CollectionProxy).not_to receive(:create_with)
      expect_any_instance_of(ActiveRecord::Associations::HasManyAssociation).not_to receive(:add_to_target)
      expect(NativeFollowReadQueries::FindPair).to receive(:call).once.and_call_original

      boundary_sql { request_follow(params: { notify: true }) }

      expect(response).to have_http_status(:ok)
      expect(Follow.find_by!(account_id: actor.id, target_account_id: target.id)).to be_notify
      expect_counts(1)
    end

    it 'keeps a stock scoped lookup when the boot-warmed direct pair read declines', :aggregate_failures do
      allow(HomeTimelineDatabase).to receive(:follow_metadata_warmed?).and_return(true)
      expect(NativeFollowReads).to receive(:find_direct_pair).once.and_return(nil)
      expect(NativeFollowReads).to receive(:find_pair).once.and_call_original

      boundary_sql { request_follow }

      expect(response).to have_http_status(:ok)
      expect_counts(1)
    end

    it 'shares one checkout for cold association scope metadata and releases it before the finder', :aggregate_failures do
      Follow.reset_column_information
      pool = Follow.connection_pool
      scope_checkouts = 0
      trace = TracePoint.new(:call) do
        if caller_locations.any? { |frame| frame.path.end_with?('app/models/concerns/account/interactions.rb') && frame.base_label == 'follow!' }
          scope_checkouts += 1
        end
      end
      expect(NativeFollowReadQueries::FindPair).to receive(:call).once.and_wrap_original do |find, db, **binds|
        expect(scope_checkouts).to eq(1)
        expect(pool).not_to be_active_connection
        find.call(db, **binds)
      end

      events = boundary_sql do
        trace.enable(target: pool.method(:checkout), target_thread: Thread.current) { request_follow }
      end

      expect(response).to have_http_status(:ok)
      expect(events).to include(have_attributes(name: 'sql.active_record', payload: include(name: 'SCHEMA')))
      expect(events.filter_map { |event| event.payload[:label] }).to include('NativeFollowReadQueries::ValidatePair')
    end

    it 'uses the temporary Rails session for validation and not for the independent write', :aggregate_failures do
      pool = Follow.connection_pool
      checkouts = 0
      trace = TracePoint.new(:call) do
        if caller_locations.any? { |frame| frame.path.end_with?('app/models/follow.rb') && frame.base_label == 'validate_each' }
          checkouts += 1
        end
      end
      now = Time.at(Time.now.to_i, 123_456_700, :nanosecond).utc
      validation_pid = nil
      expect(NativeFollowReadQueries::ValidatePair).to receive(:call).once.and_wrap_original do |read, db, **binds|
        expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
        validation_pid = db.pg.backend_pid
        read.call(db, **binds)
      end
      expect(Follow).not_to receive(:current_time_from_proper_timezone)
      expect(NativeGraphWriteQueries::InsertFollow).to receive(:call).once.and_wrap_original do |insert, db, **binds|
        expect(pool).not_to be_active_connection
        expect(db.pg.backend_pid).not_to eq(validation_pid)
        expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
        expect(binds.values_at(:created_at, :updated_at)).to eq([now.floor(6), now.floor(6)])
        insert.call(db, **binds)
      end

      events = boundary_sql do
        travel_to(now, with_usec: true) do
          trace.enable(target: pool.method(:checkout), target_thread: Thread.current) { request_follow }
        end
      end

      expect(response).to have_http_status(:ok)
      expect(checkouts).to eq(1)
      expect(last_pair_read(events)).to be_nil
    end

    it 'rejects a live duplicate at the typed validation slot without trying the INSERT', :aggregate_failures do
      winners = insert_winners_before_validation(target, clear_cache: true)
      expect(NativeGraphWriteQueries::InsertFollow).not_to receive(:call)

      competing_events = []
      events = boundary_sql(competing_events:) { request_follow(params: { notify: true }) }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body[:error]).to include('has already been taken')
      native_check = events.select { |event| event.payload[:label] == 'NativeFollowReadQueries::ValidatePair' }.sole
      expect(native_check.payload[:rows]).to eq(1)
      expect(last_pair_read(events)).to be_nil
      expect(last_pair_read(competing_events)).to have_attributes(payload: include(row_count: 0))
      expect(actor.active_relationships.sole).to have_attributes(id: winners.fetch(target.id), notify: false)
      expect_counts(1)
      expect(follows_remaining).to eq('399')
      expect_no_service_queues
    end

    it 'uses the real cached pair miss and recovers the conflicting INSERT without another charge', :aggregate_failures do
      winners = insert_winners_before_validation(target, cache_pair: true)
      expect(NativeFollowReadQueries::ValidatePair).not_to receive(:call)
      expect(NativeGraphWriteQueries::InsertFollow).to receive(:call).once.and_call_original

      events = boundary_sql { request_follow(params: { notify: true }) }

      expect(response).to have_http_status(:ok)
      expect(last_pair_read(events).payload).to include(cached: true, row_count: 0)
      insert = events.find { |event| event.payload[:label] == 'NativeGraphWriteQueries::InsertFollow' }
      expect(insert.payload[:error]).to have_attributes(sqlstate: '23505')
      expect(actor.active_relationships.sole).to have_attributes(id: winners.fetch(target.id), notify: true)
      expect_counts(1)
      expect(follows_remaining).to eq('399')
      expect(LocalNotificationWorker).to have_received(:perform_async).with(target.id, winners.fetch(target.id), 'Follow', 'follow').once
    end

    it 'makes a typed miss available through the stock Rails relation cache', :aggregate_failures do
      draft = Follow.new(account: actor, target_account: target)
      pair = Follow.where(account_id: actor.id, target_account_id: target.id)

      events = boundary_sql do
        Follow.cache do
          expect(draft.valid_for_standalone_write?(typed_pair: true)).to be(true)
          expect(pair.exists?).to be(false)
        end
      end

      expect(events.count { |event| event.payload[:label] == 'NativeFollowReadQueries::ValidatePair' }).to eq(1)
      expect(last_pair_read(events).payload).to include(cached: true, row_count: 0)
    end

    context 'with the boot-proven validator compiler' do
      around do |example|
        proof = NativeFollowPairValidation.instance_variable_get(:@direct_proof)
        example.run
      ensure
        NativeFollowPairValidation.instance_variable_set(:@direct_proof, proof)
      end

      let(:pg_options) { '-c statement_timeout=25000 -c lock_timeout=5000 -c jit=off' }

      let(:boot_proof) do
        ClimateControl.modify(PGOPTIONS: pg_options) do
          Follow.with_connection(prevent_permanent_checkout: true) do |connection|
            Follow.load_schema
            NativeFollowPairValidation.prepare_unleased(connection)
          end
        end
      end

      before { boot_proof }

      context 'with a visibility-changing option' do
        let(:pg_options) { '-c jit=off -c search_path=other,public' }

        it 'declines to prove the unleased path' do
          expect(boot_proof).to be_nil
        end
      end

      it 'checks the live pair on the idle writer before starting INSERT, without a validation checkout', :aggregate_failures do
        expect(boot_proof).to be_present
        pool = Follow.connection_pool
        validation_checkouts = 0
        trace = TracePoint.new(:call) do
          if caller_locations.any? { |frame| frame.path.end_with?('app/models/follow.rb') && frame.base_label == 'validate_each' }
            validation_checkouts += 1
          end
        end
        expect(NativeFollowReadQueries::ValidateDirectPair).to receive(:call).once.ordered.and_wrap_original do |read, db, **binds|
          expect(pool).not_to be_active_connection
          expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
          read.call(db, **binds).tap { |row| expect(row.duplicate).to be(false) }
        end
        expect(NativeGraphWriteQueries::InsertFollow).to receive(:call).once.ordered.and_wrap_original do |insert, db, **binds|
          expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
          insert.call(db, **binds)
        end

        events = boundary_sql do
          trace.enable(target: pool.method(:checkout), target_thread: Thread.current) { request_follow }
        end

        pair_slot = %w(NativeFollowReadQueries::FindAccountStat NativeFollowReadQueries::ValidateDirectPair NativeGraphWriteQueries::InsertFollow)
        expect(events.filter_map { |event| event.payload[:label] } & pair_slot).to eq(pair_slot)
        expect(response).to have_http_status(:ok)
        expect(validation_checkouts).to be_zero
        expect(last_pair_read(events)).to be_nil
      end

      it 'sees a live duplicate committed just before the validator and does not INSERT', :aggregate_failures do
        winners = insert_winners_before_validation(target, clear_cache: true)
        expect(NativeFollowReadQueries::ValidateDirectPair).to receive(:call).once.and_wrap_original do |read, db, **binds|
          read.call(db, **binds).tap { |row| expect(row.duplicate).to be(true) }
        end
        expect(NativeGraphWriteQueries::InsertFollow).not_to receive(:call)

        competing_events = []
        events = boundary_sql(competing_events:) { request_follow(params: { notify: true }) }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body[:error]).to include('has already been taken')
        expect(last_pair_read(events)).to be_nil
        expect(last_pair_read(competing_events)).to have_attributes(payload: include(row_count: 0))
        expect(actor.active_relationships.sole).to have_attributes(id: winners.fetch(target.id), notify: false)
        expect_counts(1)
        expect(follows_remaining).to eq('399')
        expect_no_service_queues
      end

      it 'lets Rails report a genuine cached miss and recover the winner without a direct re-read', :aggregate_failures do
        winners = insert_winners_before_validation(target, cache_pair: true)
        expect(NativeFollowReadQueries::ValidateDirectPair).not_to receive(:call)
        expect(NativeFollowReadQueries::ValidatePair).not_to receive(:call)
        expect(NativeGraphWriteQueries::InsertFollow).to receive(:call).once.and_call_original

        events = boundary_sql(competing_events: []) { request_follow(params: { notify: true }) }

        expect(response).to have_http_status(:ok)
        expect(last_pair_read(events).payload).to include(cached: true, row_count: 0)
        insert = events.find { |event| event.payload[:label] == 'NativeGraphWriteQueries::InsertFollow' }
        expect(insert.payload[:error]).to have_attributes(sqlstate: '23505')
        expect(actor.active_relationships.sole).to have_attributes(id: winners.fetch(target.id), notify: true)
        expect_counts(1)
        expect(follows_remaining).to eq('399')
        expect(LocalNotificationWorker).to have_received(:perform_async).with(target.id, winners.fetch(target.id), 'Follow', 'follow').once
      end

      it 'puts a true miss under the stock relation key for later Rails readers', :aggregate_failures do
        draft = Follow.new(account: actor, target_account: target)
        pair = Follow.where(account_id: actor.id, target_account_id: target.id)

        events = boundary_sql do
          Follow.cache do
            HomeTimelineDatabase.with_follow_creation_writer do |db|
              expect(draft.valid_for_standalone_write?(typed_pair: true, pair_read_db: db)).to be(true)
            end
            expect(pair.exists?).to be(false)
          end
        end

        expect(events.count { |event| event.payload[:label] == 'NativeFollowReadQueries::ValidateDirectPair' }).to eq(1)
        expect(last_pair_read(events).payload).to include(cached: true, row_count: 0)
      end

      it 'falls back to the leased validator if the direct session does not match boot policy', :aggregate_failures do
        expect(NativeFollowReadQueries::ValidateDirectPair).to receive(:call).once.and_wrap_original do |read, db, **binds|
          read.call(db, **binds.merge(search_path: 'pg_catalog')).tap { |row| expect(row.duplicate).to be_nil }
        end
        expect(NativeFollowReadQueries::ValidatePair).to receive(:call).once.and_call_original

        boundary_sql { request_follow }

        expect(response).to have_http_status(:ok)
        expect_counts(1)
      end
    end

    it 'keeps the Rails insert clock when the request already holds a writer lease' do
      allow(NativeFollowReads).to receive(:find_pair).and_wrap_original do |read, *args, &fallback|
        read.call(*args, &fallback).tap { Follow.lease_connection }
      end
      expect(Follow).to receive(:current_time_from_proper_timezone).once.and_call_original

      boundary_sql { request_follow }

      expect(response).to have_http_status(:ok)
    end

    it 'leaves a populated Rails stat cache to the actual association reader', :aggregate_failures do
      AccountStat.find_or_create_by!(account_id: actor.id)
      cache_probe = Account.find(actor.id)
      allow(ActivityPub::TagManager.instance).to receive(:generate_uri_for).and_wrap_original do |generate, draft|
        expect(cache_probe.following_count).to be_zero
        expect(draft.account.association(:account_stat)).not_to be_loaded
        generate.call(draft)
      end
      expect(NativeFollowReadQueries::FindAccountStat).not_to receive(:call)

      events = boundary_sql { request_follow }

      expect(response).to have_http_status(:ok)
      stat_reads = events.select { |event| event.payload[:name] == 'AccountStat Load' }
      expect(stat_reads.map { |event| event.payload[:cached] == true }).to eq([false, true])
    end

    it 'builds a missing actor stat and refreshes both loaded counter instances in place', :aggregate_failures do
      AccountStat.where(account_id: actor.id).delete_all
      target_stat = AccountStat.find_or_create_by!(account_id: target.id)
      validation_draft = nil
      actor_stat = nil
      allow(NativeFollowReads).to receive(:target).and_wrap_original do |read, *args|
        read.call(*args).tap { |account| NativeApiAuth.preload(account, :account_stat, target_stat) if account }
      end
      allow(ActivityPub::TagManager.instance).to receive(:generate_uri_for).and_wrap_original do |generate, draft|
        validation_draft = draft
        generate.call(draft)
      end
      expect(NativeFollowReadQueries::FindAccountStat).to receive(:call).with(anything, account_id: actor.id).once.and_call_original
      expect(NativeGraphWriteQueries::InsertFollow).to receive(:call).once.and_wrap_original do |insert, db, **binds|
        actor_stat = validation_draft.account.association(:account_stat).target
        expect(actor_stat).to be_new_record
        expect(actor_stat.account).to equal(validation_draft.account)
        expect(actor_stat).to have_attributes(following_count: 0, followers_count: 0, statuses_count: 0, last_status_at: nil)
        insert.call(db, **binds)
      end

      events = boundary_sql { request_follow }

      expect(response).to have_http_status(:ok)
      expect(events.map { |event| event.payload[:name] }).not_to include('AccountStat Load')
      expect(validation_draft.account.association(:account_stat).target).to equal(actor_stat)
      expect(validation_draft.target_account.association(:account_stat).target).to equal(target_stat)
      expect(actor_stat).to be_persisted
      expect(actor_stat).to have_attributes(id: kind_of(Integer), following_count: 1)
      expect(target_stat.followers_count).to eq(1)
      expect_counts(1)
    end

    it 'keeps token tracking and target lookup on the earlier paths without the standalone opt-in', :aggregate_failures do
      expect(NativeFollowReadQueries::FindAccountStat).not_to receive(:call)

      freeze_time do
        token.update!(last_used_at: 25.hours.ago)
        events = ClimateControl.modify(QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT: nil) do
          boundary_sql { request_follow }
        end

        expect(boundary_labels(events)).to be_empty
        expect(policy_labels(events)).to be_empty
        expect(stock_target_lookup(events)).to be_present
        expect(response).to have_http_status(:ok)
        expect(token.reload.last_used_at).to eq(Time.current)
      end
    end

    it 'uses a fresh target-user read and checks approval before confirmation', :aggregate_failures do
      target.user.update_columns(approved: false, confirmed_at: nil)
      checks = []
      allow(NativeFollowReads).to receive(:target).and_wrap_original do |read, *args|
        read.call(*args).tap do |account|
          next unless account

          allow(account).to receive(:user_pending?).and_wrap_original do |pending|
            checks << :approval
            pending.call
          end
          allow(account).to receive(:user_confirmed?).and_wrap_original do |confirmed|
            checks << :confirmation
            confirmed.call
          end
        end
      end

      events = boundary_sql { request_follow }
      expect(response).to have_http_status(:not_found)
      expect(checks).to eq([:approval])
      expect(stock_target_lookup(events)).to be_empty

      target.user.update_column(:approved, true)
      events = boundary_sql { request_follow }
      expect(response).to have_http_status(:not_found)
      expect(checks).to eq(%i(approval approval confirmation))
      expect(boundary_labels(events)).to include('NativeFollowReadQueries::Target')
      expect(stock_target_lookup(events)).to be_empty
      expect(actor.active_relationships).to be_empty
    end

    it 'keeps the stock target finder and pending request when an open account already has a follow request', :aggregate_failures do
      pending = actor.request_follow!(target)

      events = boundary_sql { request_follow(params: { notify: true }) }

      probe = events.find { |event| event.payload[:label] == 'NativeFollowReadQueries::Target' }
      expect(probe.payload[:rows]).to eq(0)
      expect(policy_labels(events)).to be_empty
      expect(stock_target_lookup(events)).to be_present
      expect(response).to have_http_status(:ok)
      expect(FollowRequests.find_pair!(actor, target)).to have_attributes(id: pending.id, notify: true)
      expect(actor.active_relationships).to be_empty
      expect_no_service_queues
    end

    it 'reads a pending request committed after the original target probe', :aggregate_failures do
      pending = nil
      expect(HomeStatusPageQueries::Follows).to receive(:call).with(anything, account_id: actor.id, target_account_id: target.id).once.and_wrap_original do |check, db, **binds|
        check.call(db, **binds).tap do
          pending = on_separate_database_connection(Follow) { actor.request_follow!(target) }
        end
      end
      expect(NativeFollowReadQueries::FindPair).not_to receive(:call)
      expect(NativeGraphWriteQueries::InsertFollow).not_to receive(:call)

      events = boundary_sql { request_follow(params: { notify: true }) }

      expect(response).to have_http_status(:ok)
      expect(events.filter_map { |event| event.payload[:label] }).to include('FollowRequestQueries::Exists')
      expect(FollowRequests.find_pair!(actor, target)).to have_attributes(id: pending.id, notify: true)
      expect(actor.active_relationships).to be_empty
      expect_no_service_queues
    end

    it 'leaves a deletion-requested target on the stock 404 path', :aggregate_failures do
      target.update_column(:requested_deletion_at, Time.current)

      events = boundary_sql { request_follow }

      probe = events.find { |event| event.payload[:label] == 'NativeFollowReadQueries::Target' }
      expect(probe.payload[:rows]).to eq(0)
      expect(stock_target_lookup(events)).to be_present
      expect(response).to have_http_status(:not_found)
      expect(actor.active_relationships).to be_empty
      expect_no_service_queues
    end

    it 'tracks last use on stock when the bearer has no user owner', :aggregate_failures do
      freeze_time do
        token.update!(resource_owner_id: nil, last_used_at: 25.hours.ago)
        events = boundary_sql { request_follow }

        expect(boundary_labels(events)).to be_empty
        expect(response).to have_http_status(:unprocessable_content)
        expect(token.reload.last_used_at).to eq(Time.current)
        expect(actor.active_relationships).to be_empty
      end
    end

    it 'keeps the last-use boundary ahead of scope denial without loading a target', :aggregate_failures do
      freeze_time do
        token.update!(scopes: 'read', last_used_at: 25.hours.ago)
        events = boundary_sql { request_follow }

        expect(boundary_labels(events)).to eq(['NativeApiAuthQueries::TrackLastUse'])
        expect(stock_target_lookup(events)).to be_empty
        expect(response).to have_http_status(:forbidden)
        expect(token.reload.last_used_at).to eq(Time.current)
        expect(actor.active_relationships).to be_empty
      end
    end

    it 'does not substitute either boundary inside an enclosing Rails transaction', :aggregate_failures do
      Follow.transaction do
        events = boundary_sql(release_fixture_lease: false) { request_follow }
        expect(boundary_labels(events)).to be_empty
        expect(policy_labels(events)).to be_empty
        expect(stock_target_lookup(events)).to be_present
        expect(response).to have_http_status(:ok)
        raise ActiveRecord::Rollback
      end
      expect(actor.active_relationships).to be_empty
    end

    context 'with the default follow lane and no write experiment flags' do
      around do |example|
        warmed = HomeTimelineDatabase.instance_variable_get(:@follow_metadata_warmed)
        proof = NativeFollowPairValidation.instance_variable_get(:@direct_proof)
        ClimateControl.modify(QSQL_FOLLOW_DEFAULT_WRITE: nil, QSQL_WRITE_EXPERIMENT: nil, QSQL_FOLLOW_READ_EXPERIMENT: nil, QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT: nil, QSQL_SKIP_BOOT: nil) { example.run }
      ensure
        HomeTimelineDatabase.instance_variable_set(:@follow_metadata_warmed, warmed)
        NativeFollowPairValidation.instance_variable_set(:@direct_proof, proof)
      end

      before do
        token.update!(last_used_at: Time.current)
        allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('production'))
        HomeTimelineDatabase.warm_follow_metadata(Rails.application.config.qsql)
        allow(Rails).to receive(:env).and_call_original
      end

      it 'admits a canonical no-hint JSON follow in stock slot order and matches the disabled lane', :aggregate_failures do
        stock_target = Fabricate(:account)
        options = { reblogs: false, notify: true, languages: %w(en es) }
        expect(NativeGraphWriteQueries::InsertFollow).to receive(:call).once.and_call_original

        events = boundary_sql { request_default_follow(params: options) }

        expect(response).to have_http_status(:ok)
        body = response.parsed_body.except(:id)
        expect(body).to include(following: true, showing_reblogs: false, notifying: true, languages: %w(en es))
        expect(bearer_read_labels(events)).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner))
        slots = %w(NativeApiAuthQueries::StatusCreateOwner NativeFollowReadQueries::Target NativeFollowReadQueries::ValidateDirectPair NativeGraphWriteQueries::InsertFollow)
        expect(events.filter_map { |event| event.payload[:label] } & slots).to eq(slots)
        expect(stock_target_lookup(events)).to be_empty

        stock_events = boundary_sql do
          ClimateControl.modify(QSQL_FOLLOW_DEFAULT_WRITE: '0') { request_default_follow(account: stock_target, params: options) }
        end

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.except(:id)).to eq(body)
        expect(bearer_read_labels(stock_events)).to be_empty
        expect(stock_target_lookup(stock_events)).to be_present
        expect(actor.active_relationships.count).to eq(2)
        expect(follows_remaining).to eq('398')
      end

      it 'does not replace a missing throttle snapshot with an independent native lookup', :aggregate_failures do
        expect(NativeApiAuth).to receive(:capture_request_token).with(anything, anything, path: "/api/v1/accounts/#{target.id}/follow").once.and_return(nil)
        expect(HomeTimelineDatabase).not_to receive(:with_follow_creation_writer)

        events = boundary_sql { request_default_follow }

        expect(response).to have_http_status(:ok)
        expect(bearer_read_labels(events)).to be_empty
        expect(stock_target_lookup(events)).to be_present
        expect(actor.active_relationships.sole.target_account_id).to eq(target.id)
      end

      it 'uses stock auth if a request-local change invalidates the token snapshot', :aggregate_failures do
        id = token.id
        interpose_after_throttle { Doorkeeper::AccessToken.where(id:).update_all(revoked_at: Time.current) }
        expect(HomeTimelineDatabase).not_to receive(:with_follow_creation_writer)

        events = boundary_sql { request_default_follow }

        expect(response).to have_http_status(:unauthorized)
        expect(bearer_read_labels(events)).to eq(['NativeApiAuthQueries::RequestToken'])
        expect(boundary_labels(events)).to be_empty
        expect(actor.active_relationships).to be_empty
      end

      it 'observes an owner change committed after throttling before reading the target', :aggregate_failures do
        actor_id = actor.id
        interpose_after_throttle do
          on_separate_database_connection(Account) { Account.where(id: actor_id).update_all(suspended_at: Time.current) }
        end
        expect(HomeTimelineDatabase).not_to receive(:with_follow_creation_writer)

        events = boundary_sql { request_default_follow }

        expect(response).to have_http_status(:forbidden)
        expect(bearer_read_labels(events)).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner))
        expect(boundary_labels(events)).to be_empty
        expect(stock_target_lookup(events)).to be_empty
        expect(actor.active_relationships).to be_empty
      end

      it 'leaves a target locked between the throttle and controller on the stock pending path', :aggregate_failures do
        target_id = target.id
        interpose_after_throttle do
          on_separate_database_connection(Account) { Account.where(id: target_id).update_all(locked: true) }
        end
        expect(HomeTimelineDatabase).not_to receive(:with_follow_creation_writer)

        events = boundary_sql { request_default_follow }

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include(following: false, requested: true)
        expect(boundary_labels(events)).to eq(['NativeFollowReadQueries::Target'])
        expect(stock_target_lookup(events)).to be_present
        expect(actor.active_relationships).to be_empty
        expect(FollowRequests.find_pair!(actor, target)).to be_present
      end

      it 'keeps unverified transport on stock but preserves the explicit diagnostic', :aggregate_failures do
        legacy_target = Fabricate(:account)
        expect(NativeGraphWriteQueries::InsertFollow).to receive(:call).once.and_call_original

        stock_events = boundary_sql { request_follow(opt_in: false, params: { notify: true }, extra_headers: { 'REQUEST_URI' => nil }) }

        expect(response).to have_http_status(:ok)
        expect(bearer_read_labels(stock_events)).to be_empty
        expect(stock_target_lookup(stock_events)).to be_present

        legacy_events = boundary_sql do
          ClimateControl.modify(QSQL_FOLLOW_DEFAULT_WRITE: '0', QSQL_WRITE_EXPERIMENT: '1', QSQL_FOLLOW_READ_EXPERIMENT: '1', QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT: '1') do
            request_follow(account: legacy_target, params: { notify: true }, extra_headers: { 'REQUEST_URI' => nil })
          end
        end

        expect(response).to have_http_status(:ok)
        expect(bearer_read_labels(legacy_events)).to eq(%w(NativeApiAuthQueries::RequestToken NativeApiAuthQueries::StatusCreateOwner))
        expect(legacy_events.filter_map { |event| event.payload[:label] }).to include('NativeGraphWriteQueries::InsertFollow')
        expect(actor.active_relationships.pluck(:notify)).to eq([true, true])
      end

      it 'lets stock handle JSON outside the default option shape without a native lookup', :aggregate_failures do
        expect(HomeTimelineDatabase).not_to receive(:with_follow_creation_writer)

        events = boundary_sql { request_default_follow(params: { reblogs: '0', notify: '1' }) }

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include(following: true, showing_reblogs: false, notifying: true)
        expect(bearer_read_labels(events)).to eq(['NativeApiAuthQueries::RequestToken'])
        expect(stock_target_lookup(events)).to be_present
      end

      it 'does not replay a committed follow if response preparation fails', :aggregate_failures do
        expect(NativeGraphWriteQueries::InsertFollow).to receive(:call).once.and_call_original
        expect(NativeFollowReads).to receive(:relationships).once.and_raise('follow render failed')

        expect { boundary_sql { request_default_follow } }.to raise_error('follow render failed')

        expect(actor.active_relationships.sole.target_account_id).to eq(target.id)
        expect_counts(1)
        expect(follows_remaining).to eq('399')
      end

      def request_default_follow(account: target, params: nil)
        path = "/api/v1/accounts/#{account.id}/follow"
        env = { 'REQUEST_URI' => path }
        if params
          post path, headers:, env:, params:, as: :json
        else
          post path, headers:, env:
        end
      end
    end

    def boundary_sql(release_fixture_lease: true, competing_events: nil, &block)
      # Fixtures run before dispatch; only the transaction control retains
      # the setup lease intentionally.
      ApplicationRecord.connection_pool.release_connection if release_fixture_lease
      pattern = /\Asql\.(?:active_record|qsql)\z/
      return capture_notifications(pattern, &block) unless competing_events

      request_thread = Thread.current
      events = []
      # A process-wide subscriber sees the independent writer's stock SQL
      # too. Keep that witness separate from the request's validation events.
      subscriber = ->(event) { (Thread.current.equal?(request_thread) ? events : competing_events) << event }
      ActiveSupport::Notifications.subscribed(subscriber, pattern, &block)
      events
    end

    def interpose_after_throttle
      key = "throttle_per_token_api:#{token.id}"
      allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, discriminator, period|
        count.call(discriminator, period).tap { yield if discriminator == key }
      end
    end

    def bearer_read_labels(events)
      events.filter_map { |event| event.payload[:label] }.grep(/\ANativeApiAuthQueries::(?:RequestToken|StatusCreateOwner|Discriminator|Lookup)\z/)
    end

    def boundary_labels(events)
      events.filter_map { |event| event.payload[:label] }.grep(/\A(?:NativeApiAuthQueries::TrackLastUse|NativeFollowReadQueries::Target)\z/)
    end

    def policy_labels(events)
      events.filter_map { |event| event.payload[:label] }.grep(/\ANativeFollowReadQueries::(?:Blocking|DomainBlockingLocal|FollowingAnyone)\z/)
    end

    def stock_target_lookup(events)
      events.select do |event|
        event.name == 'sql.active_record' && event.payload[:sql].match?(/\bFROM "accounts".*"accounts"\."requested_deletion_at" IS NULL/)
      end
    end
  end

  it 'uses the separate writer in stock quota, counter, cache and queue order', :aggregate_failures do
    list = Lists::List.create!(actor, title: 'Local accounts')
    expect(NativeGraphWriteQueries::InsertFollow).to receive(:call).once.ordered.and_wrap_original do |insert, db, **binds|
      Follow.with_connection do |connection|
        expect(connection.transaction_open?).to be(false)
        expect(db.pg.backend_pid).to_not eq(connection.raw_connection.backend_pid)
      end
      expect(HomeFeed.new(actor)).to be_regenerating
      expect(follows_remaining).to eq('400')
      insert.call(db, **binds)
    end
    expect(NativeGraphWriteQueries::IncrementFollowingCount).to receive(:call).once.ordered.and_wrap_original do |increment, db, **binds|
      expect(binds).to eq(account_id: actor.id)
      expect(follows_remaining).to eq('399')
      increment.call(db, **binds)
    end
    expect(NativeGraphWriteQueries::IncrementFollowersCount).to receive(:call).once.ordered.and_wrap_original do |increment, db, **binds|
      expect(binds).to eq(account_id: target.id)
      expect(follows_remaining).to eq('399')
      increment.call(db, **binds)
    end
    expect(Rails.cache).to receive(:delete).with(['relationships', actor.id, target.id]).once.ordered.and_wrap_original do |delete, key|
      expect_counts(1)
      expect(actor.active_relationships.sole.target_account_id).to eq(target.id)
      delete.call(key)
    end
    expect(Rails.cache).to receive(:delete).with(['relationships', target.id, actor.id]).once.ordered.and_call_original
    expect(Rails.cache).to receive(:delete).with("follow_recommendations/#{actor.id}").once.ordered.and_call_original
    expect(LocalNotificationWorker).to receive(:perform_async).with(target.id, kind_of(Integer), 'Follow', 'follow').once.ordered do |_account_id, id, _type, _event|
      # A list membership inserted here must be visible to the later merge.
      expect(Follow.find(id).target_account_id).to eq(target.id)
      Lists::Membership.create!(list:, account: target)
    end
    expect(MergeWorker).to receive(:perform_async).with(target.id, actor.id, 'home').once.ordered
    expect(MergeWorker).to receive(:push_bulk).with([list.id]).once.ordered.and_yield(list.id)

    precise_time = Time.at(Time.now.to_i + 1, 123_456_700, :nanosecond).utc
    guard_leases = capture_dispatch_leases do
      travel_to(precise_time, with_usec: true) do
        writes = capture_notifications('sql.active_record') do
          events = capture_notifications('native.write_spike') { request_follow(params: { notify: true, languages: %w(en) }) }
          expect(events.sole.payload).to include(endpoint: :account_follow, path: :native)
        end
        expect(writes.map { |event| event.payload[:sql] }).to_not include(a_string_matching(/\b(?:INSERT INTO|UPDATE) "(?:follows|account_stats)"/))
      end
    end

    expect(response).to have_http_status(200)
    expect(guard_leases).to be_empty
    expect(response.parsed_body).to include(following: true, showing_reblogs: true, notifying: true, languages: %w(en), requested: false)
    relation = actor.active_relationships.sole
    expect(relation).to have_attributes(show_reblogs: true, notify: true, languages: %w(en), created_at: precise_time.floor(6), updated_at: precise_time.floor(6))
    # The stock URI join replaces the 'payloads' path segment.
    uuid_path = %r{\A/[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}\z}
    expect(URI.parse(relation.uri)).to have_attributes(host: Rails.configuration.x.local_domain, path: uuid_path)
  end

  it 'keeps existing option edits and requests without the new opt-in on their existing writers', :aggregate_failures do
    Follow.transaction do
      events = capture_notifications('native.write_spike') { request_follow }
      expect(events.sole.payload).to include(endpoint: :account_follow, path: :stock, reason: :outer_transaction)
      expect(response).to have_http_status(200)
      expect(actor.active_relationships.exists?(target_account: target)).to be(true)
      raise ActiveRecord::Rollback
    end
    expect(actor.active_relationships).to be_empty

    ClimateControl.modify(QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT: nil) do
      guard_leases = capture_dispatch_leases do
        events = capture_notifications('native.write_spike') { request_follow }
        expect(events.sole.payload).to include(endpoint: :account_follow, path: :native)
      end
      expect(guard_leases).to_not be_empty
    end
    expect(response).to have_http_status(200)
    writes = capture_notifications('sql.qsql') { request_follow(params: { notify: true }) }
    expect(writes.map { |event| event.payload[:label] }).to include('NativeGraphWriteQueries::UpdateFollowOptions[notify]')
    expect(actor.active_relationships.sole).to have_attributes(notify: true)

    request_follow(account: Fabricate(:account), opt_in: false)
    expect(response).to have_http_status(200)
    expect(HomeTimelineDatabase).to_not have_received(:with_follow_creation_writer)
  end

  it 'creates missing counter rows with the stock defaults', :aggregate_failures do
    AccountStat.where(account_id: [actor.id, target.id]).delete_all

    request_follow

    expect(response).to have_http_status(200)
    expect(HomeTimelineDatabase).to have_received(:with_follow_creation_writer).once
    expect_counts(1)
    expect(actor.account_stat).to have_attributes(followers_count: 0, statuses_count: 0, last_status_at: nil)
    expect(target.account_stat).to have_attributes(following_count: 0, statuses_count: 0, last_status_at: nil)
  end

  it 'finds a pair that arrives before the persistence finder without a create charge or counters', :aggregate_failures do
    winner = nil
    commit_winner = prepare_other_follow(target)
    allow(StandaloneFollowWrite).to receive(:new).and_wrap_original do |build, *args, **options|
      winner = commit_winner.call
      build.call(*args, **options)
    end
    expect(NativeGraphWriteQueries::InsertFollow).not_to receive(:call)

    request_follow(params: { notify: true })

    expect(response).to have_http_status(200)
    expect(actor.active_relationships.sole).to have_attributes(id: winner, notify: true)
    expect(follows_remaining).to eq('399')
    expect_counts(1)
    expect(HomeTimelineDatabase).to_not have_received(:with_follow_creation_writer)
  end

  it 'rejects the same live validation duplicate as stock without reaching INSERT', :aggregate_failures do
    stock_target = Fabricate(:account)
    winners = insert_winners_before_validation(stock_target, target, clear_cache: true)
    expect(NativeGraphWriteQueries::InsertFollow).not_to receive(:call)

    stock_reads = capture_notifications('sql.active_record') { request_stock_follow(stock_target, params: { notify: true }) }
    expect(response).to have_http_status(422)
    stock_body = response.parsed_body
    expect(stock_body[:error]).to include('has already been taken')

    native_reads = capture_notifications('sql.active_record') { request_follow(params: { notify: true }) }

    expect(response).to have_http_status(422)
    expect(response.parsed_body).to eq(stock_body)
    [stock_reads, native_reads].each do |reads|
      validation = last_pair_read(reads).payload
      expect(validation[:cached]).to be_falsey
      expect(validation[:row_count]).to eq(1)
    end
    expect(HomeTimelineDatabase).to have_received(:with_follow_creation_writer).once
    expect(actor.active_relationships.pluck(:target_account_id, :id).to_h).to eq(winners)
    expect(winners.keys).to contain_exactly(stock_target.id, target.id)
    expect(actor.active_relationships.pluck(:notify)).to eq([false, false])
    expect(actor.reload.following_count).to eq(2)
    expect(follows_remaining).to eq('398')
    expect_no_service_queues
  end

  it 'matches stock for the same validation-slot race with normal request caching', :aggregate_failures do
    stock_target = Fabricate(:account)
    winners = insert_winners_before_validation(stock_target, target)
    stock_reads = capture_notifications('sql.active_record') { request_stock_follow(stock_target, params: { notify: true }) }
    stock_status = response.status
    stock_body = response.parsed_body.except(:id)
    expect([200, 422]).to include(stock_status)

    native_reads = nil
    native_queries = capture_notifications('sql.qsql') do
      native_reads = capture_notifications('sql.active_record') { request_follow(params: { notify: true }) }
    end

    expect(response.status).to eq(stock_status)
    expect(response.parsed_body.except(:id)).to eq(stock_body)
    expect(HomeTimelineDatabase).to have_received(:with_follow_creation_writer).once
    stock_validation = last_pair_read(stock_reads).payload
    expect(last_pair_read(native_reads).payload.values_at(:cached, :row_count)).to eq(stock_validation.values_at(:cached, :row_count))
    expect(actor.active_relationships.pluck(:target_account_id, :id).to_h).to eq(winners)
    expect(winners.keys).to contain_exactly(stock_target.id, target.id)
    expect(actor.reload.following_count).to eq(2)
    expect(follows_remaining).to eq('398')

    inserts = native_queries.select { |event| event.payload[:label] == 'NativeGraphWriteQueries::InsertFollow' }
    if stock_status == 422
      expect(inserts).to be_empty
      expect(actor.active_relationships.pluck(:notify)).to eq([false, false])
      expect_no_service_queues
    else
      expect(stock_validation[:cached]).to be(true)
      expect(inserts.sole.payload[:error]).to have_attributes(sqlstate: '23505')
      expect(actor.active_relationships.pluck(:notify)).to eq([true, true])
    end
  end

  it 'uses the stock validation errors for the total follow cap and invalid languages', :aggregate_failures do
    actor.account_stat.update!(following_count: FollowLimitValidator::LIMIT)
    expect(NativeGraphWriteQueries::InsertFollow).not_to receive(:call)
    request_follow(params: { languages: %w(invalid-language) }, opt_in: false)
    expect(response).to have_http_status(422)
    stock_error = response.parsed_body

    request_follow(params: { languages: %w(invalid-language) })

    expect(response).to have_http_status(422)
    expect(response.parsed_body).to eq(stock_error)
    expect(HomeTimelineDatabase).to have_received(:with_follow_creation_writer).once
    expect(follows_remaining).to eq('400')
    expect_no_service_queues
  end

  it 'rolls back the insert on quota rejection without touching either counter', :aggregate_failures do
    expect(NativeGraphWriteQueries::InsertFollow).to receive(:call).once.and_call_original
    expect(NativeGraphWriteQueries::IncrementFollowingCount).not_to receive(:call)
    expect(NativeGraphWriteQueries::IncrementFollowersCount).not_to receive(:call)
    freeze_time do
      redis.set("rate_limit:#{actor.id}:follows:#{Time.now.to_i / 1.day.to_i}", 400)
      request_follow
      expect(response).to have_http_status(429)
      expect(follows_remaining).to eq('0')
    end
    expect_failed_create
  end

  it 'rolls back both counters and compensates quota on a late statement error', :aggregate_failures do
    allow(NativeGraphWriteQueries::IncrementFollowersCount).to receive(:call).and_wrap_original do |increment, db, **binds|
      increment.call(db, **binds)
      db.pg.exec('SELECT 1 / 0').clear
    end

    expect { request_follow }.to raise_error(ActiveRecord::StatementInvalid, /division by zero/)
    expect(follows_remaining).to eq('400')
    expect_failed_create
  end

  it 'compensates quota if PostgreSQL rejects COMMIT on a deferred constraint', :aggregate_failures do
    allow(NativeGraphWriteQueries::IncrementFollowersCount).to receive(:call).and_wrap_original do |increment, db, **binds|
      increment.call(db, **binds).tap do
        db.pg.exec('CREATE TEMP TABLE follow_test_parent (id integer PRIMARY KEY) ON COMMIT DROP').clear
        db.pg.exec('CREATE TEMP TABLE follow_test_child (id integer REFERENCES follow_test_parent DEFERRABLE INITIALLY DEFERRED) ON COMMIT DROP').clear
        db.pg.exec('INSERT INTO follow_test_child VALUES (1)').clear
      end
    end

    expect { request_follow }.to raise_error(ActiveRecord::InvalidForeignKey)
    expect(follows_remaining).to eq('400')
    expect_failed_create
  end

  it 'recovers the insert-time unique conflict once and applies options to the winner', :aggregate_failures do
    winner = nil
    commit_winner = prepare_other_follow(target)
    expect(NativeGraphWriteQueries::InsertFollow).to receive(:call).once.and_wrap_original do |insert, db, **binds|
      winner = commit_winner.call
      insert.call(db, **binds)
    end
    expect(NativeGraphWriteQueries::IncrementFollowingCount).not_to receive(:call)
    expect(NativeGraphWriteQueries::IncrementFollowersCount).not_to receive(:call)

    events = capture_notifications('native.write_spike') { request_follow(params: { reblogs: false }) }

    expect(events.sole.payload).to include(endpoint: :account_follow, path: :stock)
    expect(response).to have_http_status(200)
    expect(actor.active_relationships.sole).to have_attributes(id: winner, show_reblogs: false)
    expect_counts(1)
    expect(follows_remaining).to eq('399')
    expect(LocalNotificationWorker).to have_received(:perform_async).with(target.id, winner, 'Follow', 'follow').once
  end

  it 'does not retry, invalidate caches, enqueue, or compensate if COMMIT acknowledgement is lost', :aggregate_failures do
    allow(HomeTimelineDatabase).to receive(:with_follow_creation_writer).and_wrap_original do |writer, &operation|
      writer.call do |db|
        allow(db).to receive(:transaction).and_wrap_original do |transaction, &write|
          transaction.call(&write)
          raise PG::ConnectionBad, "lost COMMIT acknowledgement\n"
        end
        operation.call(db)
      end
    end
    expect(NativeGraphWriteQueries::InsertFollow).to receive(:call).once.and_call_original

    expect { request_follow }.to raise_error(ActiveRecord::ConnectionFailed, /lost COMMIT acknowledgement/)
    expect(actor.active_relationships.sole.target_account_id).to eq(target.id)
    expect_counts(1)
    expect(follows_remaining).to eq('399')
    expect_no_cache_deletes
    expect_no_service_queues
  end

  def request_follow(account: target, opt_in: true, params: {}, extra_headers: {})
    request_headers = opt_in ? headers.merge('X-Qsql-Write' => '1') : headers
    post "/api/v1/accounts/#{account.id}/follow", headers: request_headers.merge(extra_headers), params:, as: :json
  end

  def request_stock_follow(account, params:)
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: nil) { request_follow(account:, params:, opt_in: false) }
  end

  def insert_winners_before_validation(*accounts, clear_cache: false, cache_pair: false)
    request_thread = Thread.current
    actor_id = actor.id
    competing_follows = accounts.to_h { |account| [account.id, prepare_other_follow(account)] }
    {}.tap do |winners|
      allow(ActivityPub::TagManager.instance).to receive(:generate_uri_for).and_wrap_original do |generate, draft|
        if Thread.current.equal?(request_thread) && draft.instance_of?(Follow) && draft.account_id == actor_id &&
           (commit_winner = competing_follows.delete(draft.target_account_id))
          # This stock before-validation hook runs after the persistence finder
          # in both modes. Reset only the test request's cache for the live-read
          # control, before the other writer commits and the validator reads.
          if cache_pair
            expect(Follow.where(account_id: draft.account_id, target_account_id: draft.target_account_id).exists?).to be(false)
          end
          Follow.connection_pool.clear_query_cache if clear_cache
          winners[draft.target_account_id] = commit_winner.call
        end
        generate.call(draft)
      end
    end
  end

  def last_pair_read(events)
    events.reverse_each.find do |event|
      event.payload[:name] == 'Follow Exists?' && event.payload[:sql].include?('"follows"."target_account_id"')
    end
  end

  def capture_dispatch_leases
    calls = []
    trace = TracePoint.new(:call) do
      location = caller_locations(1).find { |frame| frame.base_label == 'native_write_rejection' }
      calls << location if location
    end
    # Observe the real call only during dispatch. Policy and validation are
    # allowed to lease a Rails adapter, and must not be stubbed by this spec.
    trace.enable(target: ApplicationRecord.method(:lease_connection), target_thread: Thread.current) { yield }
    calls
  end

  def prepare_other_follow(account)
    # Separate model instances from committed fixtures, loaded before the
    # request. Only the actual stock write runs in the contested callback.
    competing_actor = Account.find(actor.id)
    competing_target = Account.find(account.id)
    -> do
      on_separate_database_connection(Follow) { competing_actor.follow!(competing_target, rate_limit: true).id }
    end
  end

  def follows_remaining
    RateLimiter.new(actor, family: :follows).to_headers.fetch('X-RateLimit-Remaining')
  end

  def expect_counts(count)
    expect(actor.reload.following_count).to eq(count)
    expect(target.reload.followers_count).to eq(count)
  end

  def expect_failed_create
    expect(actor.active_relationships).to be_empty
    expect_counts(0)
    expect(HomeFeed.new(actor)).to be_regenerating
    expect_no_cache_deletes
    expect_no_service_queues
  end

  def expect_no_cache_deletes
    expect(Rails.cache).to_not have_received(:delete).with(['relationships', actor.id, target.id])
    expect(Rails.cache).to_not have_received(:delete).with(['relationships', target.id, actor.id])
    expect(Rails.cache).to_not have_received(:delete).with("follow_recommendations/#{actor.id}")
  end

  def expect_no_service_queues
    expect(LocalNotificationWorker).to_not have_received(:perform_async)
    expect(MergeWorker).to_not have_received(:perform_async)
    expect(MergeWorker).to_not have_received(:push_bulk)
  end
end
