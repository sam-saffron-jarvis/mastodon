# frozen_string_literal: true

module Api::NativeWriteExperiment
  private

  def native_write_enabled?
    ENV['QSQL_WRITE_EXPERIMENT'] == '1' && request.headers['X-Qsql-Write'] == '1'
  end

  # A candidate returns nil only before effects, or a truthy result on success.
  # The controller retains its authorization and rendering. Exceptions propagate:
  # never retry a guessed partial mutation on the stock path.
  def native_write(endpoint, lease_connection: true, enabled: native_write_enabled?)
    return unless enabled

    reason = native_write_rejection(lease_connection:)
    result = yield unless reason
    ActiveSupport::Notifications.instrument('native.write_spike', endpoint:, path: result ? :native : :stock,
                                                                     reason: reason || (result ? :supported : :unsupported_shape))
    result
  end

  def native_write_rejection(lease_connection:)
    return :unsupported_method unless request.post? || request.put? || request.patch? || request.delete?
    return :read_replica if replica_enabled? || ApplicationRecord.current_role != ActiveRecord::Base.current_role

    pool = ApplicationRecord.connection_pool
    return :separate_connection unless pool.equal?(ActiveRecord::Base.connection_pool)
    # A standalone writer needs only to reject an existing Rails transaction
    # or a write-preventing context. Do not acquire an adapter for that check.
    return :read_only if !lease_connection && (pool.db_config.replica? || ApplicationRecord.current_preventing_writes)

    connection = lease_connection ? ApplicationRecord.lease_connection : pool.active_connection
    return :read_only if connection&.preventing_writes?
    return :outer_transaction if connection&.transaction_open?

    nil
  end
end
