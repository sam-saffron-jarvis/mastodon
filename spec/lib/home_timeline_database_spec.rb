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
