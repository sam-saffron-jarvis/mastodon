# frozen_string_literal: true

module Follow::NativeDelete
  extend ActiveSupport::Concern

  def destroy_with_native_delete!
    previous = @native_delete
    @native_delete = instance_of?(Follow) && !Follow.connection_pool.active_connection&.transaction_open?
    destroy!
  ensure
    @native_delete = previous
  end

  private

  def _delete_row
    return super unless @native_delete && Follow.table_name == 'follows'
    return super if Follow.current_scope || Follow.global_current_scope || Follow.default_scopes?
    return super unless Follow.current_role == :writing && Follow.current_shard == :default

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
      source.with(connection_owner: Follow) { |db| NativeUnfollowQueries::DeleteFollow.call(db, id: constraints.fetch('id')) }
    end
  end
end
