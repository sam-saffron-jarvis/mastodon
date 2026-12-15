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
    expect(Qsql.source).to receive(:with).with(connection_owner: ApplicationRecord).and_call_original
    expect(Qsql.direct_source).not_to receive(:with)

    described_class.with { |db| HomeTimelineDatabaseSpecQueries::Database.call(db) }
  end

  context 'when using the direct source' do
    before { allow(described_class).to receive(:direct_available?).and_return(true) }

    it 'reads a setting on the explicit lease without using an unrelated Rails cache entry', :aggregate_failures do
      key = 'local_live_feed_access'
      expected = Setting[key]
      Rails.cache.delete(Setting.cache_key(key))
      pool = ApplicationRecord.connection_pool
      pool.release_connection

      ApplicationRecord.cache do
        pool.query_cache.compute_if_absent([:unrelated_setting_predicate, []]) { ActiveRecord::Result.empty }
        expect(described_class).not_to be_status_creation_reader_available(ApplicationRecord)
        expect(Qsql.direct_source).to receive(:with).with(connection_owner: ApplicationRecord).once.and_call_original
        expect(Setting[key, source: described_class]).to eq(expected)
        expect(pool).not_to be_active_connection
      end
    end

    it 'permits the scoped write on the primary and translates insert races', :aggregate_failures do
      allow(ApplicationRecord.connection_pool).to receive(:checkout).and_call_original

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
      expect(ApplicationRecord.connection_pool).not_to have_received(:checkout)
    ensure
      ApplicationRecord.connection_pool.with_connection { |connection| connection.delete("DELETE FROM user_roles WHERE id = #{Integer(attributes[:id])}") }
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
          replica_pool = ApplicationRecord.connection_pool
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
          Qsql.direct_source.with(connection_owner: ApplicationRecord, allowed_writes:) do |db|
            expect { NativeApiAuthQueries::InsertEveryone.call(db, **attributes) }.to raise_error(ActiveRecord::ReadOnlyError, /selected pool's role is :reading/)
          end
        end
      end
    end
  end

  it 'authorizes only the shared follow writer, without a standalone follow lease', :aggregate_failures do
    grants = Rails.configuration.x.qsql_direct_write_grants
    expect(grants).not_to have_key(:follow_creation)
    expect(grants.values.flatten.grep(/NativeUnfollowQueries|NativeGraphWriteQueries::.*Follow/)).to be_empty
    expect(grants.values.flatten).to include(FollowQueries::Insert.variant.label, FollowQueries::Delete.variant.label)
  end
end
