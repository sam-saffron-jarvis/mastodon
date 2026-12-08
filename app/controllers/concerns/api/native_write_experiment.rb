# frozen_string_literal: true

module Api::NativeWriteExperiment
  private

  def native_write_enabled?
    ENV['QSQL_WRITE_EXPERIMENT'] == '1' && request.headers['X-Qsql-Write'] == '1'
  end

  # A candidate returns nil only before effects, or a truthy result on success.
  # The controller retains its authorization and rendering. Exceptions propagate:
  # never retry a guessed partial mutation on the stock path.
  def native_write(endpoint)
    return unless native_write_enabled?

    reason = native_write_rejection
    result = yield unless reason
    ActiveSupport::Notifications.instrument('native.write_spike', endpoint:, path: result ? :native : :stock,
                                                                     reason: reason || (result ? :supported : :unsupported_shape))
    result
  end

  def native_write_rejection
    return :unsupported_method unless request.post? || request.put? || request.patch? || request.delete?
    return :read_replica if replica_enabled? || ApplicationRecord.current_role != ActiveRecord::Base.current_role
    return :separate_connection unless ApplicationRecord.connection_pool.equal?(ActiveRecord::Base.connection_pool)

    connection = ApplicationRecord.lease_connection
    return :read_only if connection.preventing_writes?
    return :outer_transaction if connection.transaction_open?

    nil
  end
end
