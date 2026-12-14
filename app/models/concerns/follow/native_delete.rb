# frozen_string_literal: true

module Follow::NativeDelete
  extend ActiveSupport::Concern
  # The Rails row-delete hook and raw-connection contract are private APIs.
  AR_VERSION = Gem::Version.new('8.1.4.1')
  private_constant :AR_VERSION

  def destroy_with_native_delete!
    previous = @native_delete
    @native_delete = instance_of?(Follow) && !Follow.connection_pool.active_connection&.transaction_open?
    destroy!
  ensure
    @native_delete = previous
  end

  private

  def _delete_row
    return super unless @native_delete && Follow.table_name == 'follows' && Follow.primary_key == 'id' && !Follow.locking_enabled?
    return super unless ActiveRecord.gem_version == AR_VERSION && ActiveRecord.query_transformers.empty? && ActiveRecord.db_warnings_action.nil?
    return super unless Follow.columns_hash['id']&.sql_type == 'bigint'
    return super if Follow.current_scope || Follow.global_current_scope || Follow.default_scopes?
    return super unless Follow.current_role == :writing && Follow.current_shard == :default && !Follow.current_preventing_writes

    statement = NativeUnfollowQueries::DeleteFollow.variant
    return super unless statement.compiled?

    pool = Follow.connection_pool
    connection = pool.active_connection
    source = Qsql.source
    return super unless source.instance_of?(Qsql::Rails::Source) && connection.is_a?(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter)
    return super unless connection.open_transactions == 1 && !connection.preventing_writes?

    constraints = _query_constraints_hash
    return super unless constraints.keys == ['id'] && constraints['id'].is_a?(Integer)

    # Rails still owns the transaction and callbacks. Return its expected row
    # count, including zero, and never fall back after handing off to qsql.
    connection.mark_transaction_written
    pool.with_connection(prevent_permanent_checkout: true) do
      connection.send(:with_raw_connection, allow_retry: false) do
        source.with(connection_owner: ApplicationRecord) do |db|
          statement.call(db.unprepared, id: constraints.fetch('id')).tap { connection.send(:verified!) }
        end
      rescue Mastodon::Persistence::ReadOnlyError => e
        raise e.cause, cause: nil if e.cause.is_a?(PG::ReadOnlySqlTransaction)

        raise
      end
    end
  end
end
