# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Mastodon::QsqlRuntime::StandaloneSource do
  module LeaseQueries
    extend Qsql::Queries

    Touch = exec 'UPDATE users SET updated_at = CURRENT_TIMESTAMP WHERE FALSE'
  end

  let(:labels) { [LeaseQueries::Touch.variant.label] }
  let(:source) { described_class.new(pool_size: 2, allowed_writes: labels).tap(&:validate_allowed_writes!) }

  after { source.disconnect! }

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
