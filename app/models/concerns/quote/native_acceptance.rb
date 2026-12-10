# frozen_string_literal: true

module Quote::NativeAcceptance
  extend ActiveSupport::Concern

  module AcceptanceValues; end
  private_constant :AcceptanceValues

  class_methods do
    def _update_record(values, constraints)
      return super unless values.is_a?(AcceptanceValues) && constraints.keys == ['id'] && constraints['id'].is_a?(Integer)
      return super unless [%w(state), %w(state updated_at)].include?(values.keys.sort) && values['state'].value_for_database == 1
      return super unless table_name == 'quotes' && !current_scope && !global_current_scope && !default_scopes?(all_queries: true)

      connection = connection_pool.active_connection
      return super unless connection&.open_transactions == 1 && connection.connected?

      query = NativeStatusCreationQueries::AcceptPendingQuote
      binds = { id: constraints['id'] }
      if values.key?('updated_at')
        time = values['updated_at'].value_for_database
        return super unless time.is_a?(Time)

        binds[:updated_at] = time.getutc.floor(6)
        query = query.variant(:updated_at)
      else
        query = query.variant
      end
      execute_quote_acceptance(connection, query, binds)
    end

    private

    def execute_quote_acceptance(connection, statement, binds)
      # Keep Rails' affected-row result, particularly zero rows. Rails alone
      # decides whether to run the update-commit callback.
      connection_pool.with_connection(prevent_permanent_checkout: true) do
        Qsql.source.with(connection_owner: self) { |db| statement.call(db, **binds) }
      end
    rescue PG::Error => e
      raise connection.send(:translate_exception_class, e, statement.sql, [])
    end
  end

  private

  def native_quote_acceptance_available?
    return false unless instance_of?(Quote) && persisted? && !readonly? && !frozen? && pending? && !legacy? && activity_uri.nil? && approval_uri.nil? && !has_changes_to_save?
    return false if DatabaseHelper.replica_enabled? || ActiveRecord.default_timezone != :utc || Quote.current_role != :writing || Quote.current_preventing_writes || Quote.current_shard != :default
    return false if Quote.current_scope || Quote.global_current_scope || Quote.default_scopes?(all_queries: true)

    pool = Quote.connection_pool
    pool.equal?(Status.connection_pool) && !pool.active_connection&.transaction_open?
  end

  def attributes_with_values(attribute_names)
    super.tap { |values| values.extend(AcceptanceValues) if @native_quote_acceptance && persisted? && accepted? }
  end
end
