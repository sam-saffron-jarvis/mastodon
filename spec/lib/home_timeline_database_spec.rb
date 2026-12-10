# frozen_string_literal: true

require 'rails_helper'

RSpec.describe HomeTimelineDatabase, use_transactional_tests: false do
  module HomeTimelineDatabaseSpecQueries
    extend Qsql::Queries

    Database = value('SELECT current_database()::text')
  end

  let(:attributes) { { id: -901, permissions: UserRole::Flags::DEFAULT, position: UserRole::NOBODY_POSITION, now: Time.current } }

  it 'keeps the default Rails source and validates exact parent-stat labels', :aggregate_failures do
    settings = Rails.configuration.qsql
    query = NativeStatusCreationQueries::UpdateParentStatusStat
    labels = query.combinations(8).map { |parts| query.variant(*parts).label }

    expect(Qsql.source).to be_a(Qsql::Rails::Source)
    expect(Qsql.direct_source).to be_a(Qsql::Rails::DirectSource)
    expect(settings.direct_pool_size).to eq(2)
    expect(settings.allowed_writes.grep(/\A#{Regexp.escape(query.name)}/)).to match_array(labels)
    expect(Rails.configuration.x.qsql_direct_write_grants.fetch(:status_creation)).to include(*labels)
  end

  it 'uses the default Rails source outside production' do
    expect(Qsql.source).to receive(:with).with(connection_owner: Status).and_call_original
    expect(Qsql.direct_source).not_to receive(:with)

    described_class.with { |db| HomeTimelineDatabaseSpecQueries::Database.call(db) }
  end

  context 'when using the direct source' do
    before { allow(described_class).to receive(:direct_available?).and_return(true) }

    it 'allows a string-key quote setting read with unrelated Rails cache entries', :aggregate_failures do
      pool = Setting.connection_pool
      pool.release_connection

      Setting.cache do
        pool.query_cache.compute_if_absent([:unrelated_quote_predicate, []]) { ActiveRecord::Result.empty }
        expect(described_class).not_to be_status_creation_reader_available(Setting)
        expect(described_class).to be_quote_setting_reader_available

        Setting.with_connection do
          expect(described_class).not_to be_quote_setting_reader_available
        end
      end
    end

    it 'permits the scoped write on the primary and translates insert races', :aggregate_failures do
      expect(Qsql.source).not_to receive(:with)
      allow(Status.connection_pool).to receive(:checkout).and_call_original

      ActiveRecord::Base.while_preventing_writes do
        expect { described_class.insert_everyone(**attributes) }.to raise_error(ActiveRecord::ReadOnlyError)
      end

      expect(described_class.insert_everyone(**attributes).id).to eq(attributes[:id])
      expect { described_class.insert_everyone(**attributes) }.to raise_error(ActiveRecord::RecordNotUnique) do |error|
        expect(error.cause).to be_a(PG::UniqueViolation)
      end

      described_class.with do |db|
        expect { NativeApiAuthQueries::InsertEveryone.call(db, **attributes) }.to raise_error(ActiveRecord::ReadOnlyError, /not permitted by this sidecar lease/)
      end
      expect(Status.connection_pool).not_to have_received(:checkout)
    ensure
      UserRole.where(id: attributes[:id]).delete_all
    end

    context 'with a replica role' do
      around do |example|
        handler = ApplicationRecord.connection_handler
        owner = ApplicationRecord.connection_specification_name
        existing = handler.retrieve_connection_pool(owner, role: :reading)
        connection_class = ApplicationRecord.connection_class?
        unless existing
          replica = ActiveRecord::Base.configurations.configs_for(env_name: Rails.env, name: 'replica', include_hidden: true)
          handler.establish_connection(replica, owner_name: ApplicationRecord, role: :reading)
        end
        ApplicationRecord.connection_class = true
        example.run
      ensure
        handler.remove_connection_pool(owner, role: :reading) unless existing
        ApplicationRecord.connection_class = connection_class
      end

      it 'uses a distinct reader, preserves explicit primary reads, and refuses reader writes', :aggregate_failures do
        expect(Qsql.source).not_to receive(:with)
        primary_pool = ActiveRecord::Base.connection_pool
        writer = described_class.with { |db| db.pg.backend_pid }

        ApplicationRecord.connected_to(role: :reading) do
          replica_pool = Status.connection_pool
          expect(replica_pool.db_config).to be_replica
          reader = described_class.with do |db|
            expect(HomeTimelineDatabaseSpecQueries::Database.call(db)).to eq(replica_pool.db_config.database)
            db.pg.backend_pid
          end
          primary = described_class.with(connection_owner: ActiveRecord::Base) { |db| db.pg.backend_pid }
          expect(reader).not_to eq(writer)
          expect(primary).to eq(writer)
          expect(replica_pool).not_to be_active_connection
          expect(primary_pool).not_to be_active_connection

          allowed_writes = Rails.configuration.x.qsql_direct_write_grants.fetch(:everyone_role)
          Qsql.direct_source.with(connection_owner: UserRole, allowed_writes:) do |db|
            expect { NativeApiAuthQueries::InsertEveryone.call(db, **attributes) }.to raise_error(ActiveRecord::ReadOnlyError, /selected pool's role is :reading/)
          end
        end
      end
    end
  end

  describe '.warm_follow_metadata' do
    let(:qsql) { Rails.configuration.qsql }
    let(:pool) { Follow.connection_pool }

    around do |example|
      ClimateControl.modify(QSQL_FOLLOW_DEFAULT_WRITE: '0', QSQL_WRITE_EXPERIMENT: '1', QSQL_FOLLOW_READ_EXPERIMENT: '1', QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT: '1', QSQL_SKIP_BOOT: nil) { example.run }
    end

    before do
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('production'))
      allow(qsql).to receive(:skip_boot).and_return(false)
      allow(described_class).to receive(:follow_creation_writer_available?).and_return(true)
      allow(pool).to receive(:with_connection).and_call_original
    end

    it 'loads real model metadata and proves the key under the temporary writer lease' do
      connection = instance_double(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter)
      expect(pool).to receive(:with_connection).with(prevent_permanent_checkout: true).once.ordered.and_yield(connection)
      expect(Follow).to receive(:table_exists?).once.ordered.and_return(true)
      expect(Follow).to receive(:load_schema).once.ordered
      expect(Follow).to receive(:primary_key).once.ordered.and_return('id')
      expect(NativeFollowPairValidation).to receive(:prepare_unleased).with(connection).once.ordered

      described_class.warm_follow_metadata(qsql)
    end

    it 'warms real metadata for the default lane without enabling any legacy write opt-in' do
      connection = instance_double(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter)
      expect(pool).to receive(:with_connection).with(prevent_permanent_checkout: true).once.ordered.and_yield(connection)
      expect(Follow).to receive(:table_exists?).once.ordered.and_return(true)
      expect(Follow).to receive(:load_schema).once.ordered
      expect(Follow).to receive(:primary_key).once.ordered.and_return('id')
      expect(NativeFollowPairValidation).to receive(:prepare_unleased).with(connection).once.ordered

      ClimateControl.modify(QSQL_FOLLOW_DEFAULT_WRITE: nil, QSQL_WRITE_EXPERIMENT: nil, QSQL_FOLLOW_READ_EXPERIMENT: nil, QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT: nil) do
        described_class.warm_follow_metadata(qsql)
      end
    end

    it 'does not borrow for a non-production or disabled follow lane' do
      expect(pool).not_to receive(:with_connection).with(prevent_permanent_checkout: true)
      ClimateControl.modify(QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT: nil) { described_class.warm_follow_metadata(qsql) }

      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('development'))
      described_class.warm_follow_metadata(qsql)
    end

    it 'respects both existing skip-boot controls' do
      expect(pool).not_to receive(:with_connection).with(prevent_permanent_checkout: true)
      ClimateControl.modify(QSQL_SKIP_BOOT: '1') { described_class.warm_follow_metadata(qsql) }

      allow(qsql).to receive(:skip_boot).and_return(true)
      described_class.warm_follow_metadata(qsql)
    end

    it 'does not borrow for an unsupported writer' do
      allow(described_class).to receive(:follow_creation_writer_available?).and_return(false)
      expect(pool).not_to receive(:with_connection).with(prevent_permanent_checkout: true)

      described_class.warm_follow_metadata(qsql)
    end

    it 'leaves a missing table on normal lazy discovery' do
      allow(pool).to receive(:with_connection).with(prevent_permanent_checkout: true).and_yield(nil)
      allow(Follow).to receive(:table_exists?).and_return(false)
      expect(Follow).not_to receive(:load_schema)
      expect(Follow).not_to receive(:primary_key)

      described_class.warm_follow_metadata(qsql)
    end

    it 'does not fail boot if the optional metadata load fails' do
      allow(pool).to receive(:with_connection).with(prevent_permanent_checkout: true).and_yield(nil)
      allow(Follow).to receive(:table_exists?).and_return(true)
      allow(Follow).to receive(:load_schema).and_raise(ActiveRecord::StatementInvalid)
      expect(Rails.logger).to receive(:warn).with('Standalone follow metadata warmup skipped (ActiveRecord::StatementInvalid)')

      described_class.warm_follow_metadata(qsql)
    end
  end
end
