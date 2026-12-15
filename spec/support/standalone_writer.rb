# frozen_string_literal: true

# Rails-backed fixtures alone don't exercise production grants. Commit the
# fixture first, then switch only the operation being tested to qsql's own
# pool. No process-wide QSQL_AR_FREE toggle or extra test-only grants.
RSpec.shared_context 'with the standalone writer' do
  def with_standalone_writer
    raise 'standalone fixtures must be committed' if ApplicationRecord.lease_connection.transaction_open?

    source = Mastodon::QsqlRuntime::StandaloneSource.new(pool_size: 2, allowed_writes: Rails.configuration.qsql.allowed_writes)
    source.validate_allowed_writes!
    RSpec::Mocks.with_temporary_scope do
      allow(Qsql).to receive(:source).and_return(source)
      # Qsql.with forwards through @source, not the source accessor. Both
      # entry points must see the same lease, especially inside a transaction.
      allow(Qsql).to receive(:with) { |&block| source.with(&block) }
      yield source
    end
  ensure
    source&.disconnect!
  end
end
