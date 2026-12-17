# frozen_string_literal: true

require 'rails_helper'
require 'open3'

RSpec.describe 'Offline query discovery' do
  it 'loads every query file without the Rails autoloader or Active Support extensions' do
    # A fresh process is essential: the parent already loaded the namespaces.
    files = Dir['app/queries/**/*.rb', 'app/features/**/queries.rb', base: Rails.root]
    out, err, result = Open3.capture3(RbConfig.ruby, Gem.bin_path('qsql', 'qsql'), 'list', '--json', *files, chdir: Rails.root)
    expect(out).not_to be_empty, err
    catalog = JSON.parse(out)
    expect(catalog.fetch('errors')).to be_empty
    expect(result).to be_success, err
    paths = catalog.fetch('queries').map { |query| query.fetch('location').sub(/:\d+\z/, '') }
    expect(paths.uniq).to match_array(files)
  end
end

RSpec.describe Mastodon::QsqlRuntime::StandaloneSource do
  module LeaseQueries
    extend Qsql::Queries

    Lookup = value 'SELECT id FROM users WHERE id = :id /*lock*/'
    Lookup.optional(:lock, 'FOR UPDATE')
    Touch = exec 'UPDATE users SET updated_at = CURRENT_TIMESTAMP WHERE FALSE'
  end

  let(:labels) { [LeaseQueries::Touch.variant.label] }
  let(:source) { described_class.new(pool_size: 2, allowed_writes: labels).tap(&:validate_allowed_writes!) }

  after { source.disconnect! }

  it 'rejects the read shape even when the locking variant is writable' do
    reads = LeaseQueries::Lookup
    grants = [reads.label, reads.variant(:lock).label]
    misconfigured = described_class.new(pool_size: 1, allowed_writes: grants)

    expect { misconfigured.validate_allowed_writes! }.to raise_error(Qsql::DefinitionError, /LeaseQueries::Lookup".*not a write query/)
    expect(misconfigured).not_to be_writes_validated
  ensure
    misconfigured&.disconnect!
  end

  it 'does not impose the restriction of one checkout on a simultaneous writer' do
    source.with(allowed_writes: []) do |restricted|
      # qsql leases a separate connection per fiber, without relying on timing.
      written = Fiber.new { source.with { |writer| LeaseQueries::Touch.call(writer) } }.resume

      expect(written).to eq(0)
      expect { LeaseQueries::Touch.call(restricted) }.to raise_error(Mastodon::Persistence::ReadOnlyError)
    end
  end

  it 'cannot widen a lease through a nested checkout or transaction' do
    source.with(allowed_writes: []) do
      source.with(allowed_writes: labels) do |db|
        expect { LeaseQueries::Touch.call(db) }.to raise_error(Mastodon::Persistence::ReadOnlyError)
      end
      source.transaction do |db|
        expect { LeaseQueries::Touch.call(db) }.to raise_error(Mastodon::Persistence::ReadOnlyError)
      end
    end
  end

  it 'restores the surrounding grant after an exception' do
    source.with(allowed_writes: labels) do |db|
      expect do
        source.with(allowed_writes: []) { |inner| LeaseQueries::Touch.call(inner) }
      end.to raise_error(Mastodon::Persistence::ReadOnlyError)
      expect(LeaseQueries::Touch.call(db)).to eq(0)
    end
  end
end

RSpec.describe Mastodon::Persistence do
  it 'retains the PG cause and class prefix for raw constraint violations' do
    error = PG::UniqueViolation.new('duplicate')
    expect { described_class.with_pg_errors { raise error } }
      .to raise_error(described_class::RecordNotUnique, 'PG::UniqueViolation: duplicate') { |e| expect(e.cause).to equal(error) }
  end

  it 'preserves the original unknown and connection failures, including their backtraces' do
    [PG::Error.new('other'), PG::ConnectionBad.new('closed')].each do |error|
      error.set_backtrace(['original'])
      expect { described_class.with_pg_errors { raise error } }.to raise_error(error.class) do |caught|
        expect(caught).to equal(error)
        expect(caught.backtrace).to eq(['original'])
      end
    end
  end

  it 'retains the distinct cancellation behavior of the list and announcement reads' do
    expect { described_class.with_pg_errors { raise PG::QueryCanceled } }.to raise_error(described_class::QueryCanceled)
    expect { described_class.with_pg_errors(translate_cancellation: false) { raise PG::QueryCanceled } }.to raise_error(PG::QueryCanceled)
  end
end
