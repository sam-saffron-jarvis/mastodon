# frozen_string_literal: true

require 'rails_helper'

RSpec.describe HomeTimelineDatabase do
  module HomeTimelineDatabaseSpecQueries
    extend Qsql::Queries

    Database = value('SELECT current_database()::text')
    Write = exec('UPDATE settings SET value = value WHERE false')
  end

  let(:config) { ApplicationRecord.connection_db_config }
  let(:qsql) { Rails.application.config.qsql }
  let(:configs) { instance_double(ActiveRecord::DatabaseConfigurations) }

  before do
    allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('production'))
    allow(configs).to receive(:configs_for).with(env_name: 'production', name: 'primary', include_hidden: true).and_return(config)
    allow(configs).to receive(:configs_for).with(env_name: 'production', name: 'replica', include_hidden: true).and_return(config)
    described_class.configure(configs, qsql, replica: true)
  end

  after do
    described_class.remove_instance_variable(:@pools).values.uniq.each(&:disconnect!)
  end

  it 'routes to distinct direct pools without checking out a Rails connection', :aggregate_failures do
    expect(Qsql.source).not_to receive(:with)
    readers = [:writing, :reading].map do |role|
      allow(ApplicationRecord).to receive(:current_role).and_return(role)
      described_class.with do |db|
        expect(HomeTimelineDatabaseSpecQueries::Database.call(db)).to eq(config.database)
        db.pg.backend_pid
      end
    end
    expect(readers.uniq.size).to eq(2)
  end

  it 'keeps the primary connection for an explicit Active Record base read inside the page reader' do
    allow(ApplicationRecord).to receive(:current_role).and_return(:reading)
    reader = described_class.with { |db| db.pg.backend_pid }
    primary = described_class.with(connection_owner: ActiveRecord::Base) { |db| db.pg.backend_pid }

    expect(primary).not_to eq(reader)
  end

  describe '.warm_follow_metadata' do
    let(:pool) { Follow.connection_pool }

    around do |example|
      ClimateControl.modify(QSQL_FOLLOW_DEFAULT_WRITE: '0', QSQL_WRITE_EXPERIMENT: '1', QSQL_FOLLOW_READ_EXPERIMENT: '1', QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT: '1', QSQL_SKIP_BOOT: nil) { example.run }
    end

    before do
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

  describe '.insert_everyone', use_transactional_tests: false do
    let(:attributes) { { id: -901, permissions: UserRole::Flags::DEFAULT, position: UserRole::NOBODY_POSITION, now: Time.current } }

    after { UserRole.where(id: attributes[:id]).delete_all }

    it 'permits the named write only in a writable writer context and translates insert races', :aggregate_failures do
      allow(ApplicationRecord).to receive(:current_preventing_writes).and_return(true)
      expect { described_class.insert_everyone(**attributes) }.to raise_error(ActiveRecord::ReadOnlyError)

      allow(ApplicationRecord).to receive(:current_preventing_writes).and_return(false)
      allow(ApplicationRecord).to receive(:current_role).and_return(:reading)
      expect { described_class.insert_everyone(**attributes) }.to raise_error(ActiveRecord::ReadOnlyError)

      allow(ApplicationRecord).to receive(:current_role).and_return(:writing)
      expect(described_class.insert_everyone(**attributes).id).to eq(attributes[:id])
      expect { described_class.insert_everyone(**attributes) }.to raise_error(ActiveRecord::RecordNotUnique)

      described_class.with do |db|
        expect { HomeTimelineDatabaseSpecQueries::Write.call(db) }.to raise_error(ActiveRecord::ReadOnlyError)
      end
    end
  end

  it 'rejects writes on the reader without mutating the server session' do
    allow(ApplicationRecord).to receive(:current_role).and_return(:reading)

    described_class.with do |db|
      expect { HomeTimelineDatabaseSpecQueries::Write.call(db) }.to raise_error(ActiveRecord::ReadOnlyError)
    end
  end
end
