# frozen_string_literal: true

module StatusStat::NativeQuoteCounter
  extend ActiveSupport::Concern

  module CounterValues; end
  UPDATE_COLUMNS = [%w(quotes_count), %w(quotes_count updated_at)].freeze
  REQUIRED_INTEGERS = %w(favourites_count quotes_count reblogs_count replies_count status_id).freeze
  OPTIONAL_INTEGERS = %w(untrusted_favourites_count untrusted_reblogs_count).freeze
  TIMESTAMPS = %w(created_at updated_at).freeze
  INSERT_COLUMNS = (REQUIRED_INTEGERS + OPTIONAL_INTEGERS + TIMESTAMPS).sort.freeze
  private_constant :CounterValues, :UPDATE_COLUMNS, :REQUIRED_INTEGERS, :OPTIONAL_INTEGERS, :TIMESTAMPS, :INSERT_COLUMNS

  class_methods do
    def native_quote_counter_available?
      return false if DatabaseHelper.replica_enabled? || ActiveRecord.default_timezone != :utc || current_role != :writing || current_preventing_writes || current_shard != :default
      return false if table_name != 'status_stats' || current_scope || global_current_scope || default_scopes?

      pool = connection_pool
      connection = pool.active_connection
      pool.equal?(Status.connection_pool) && pool.equal?(Quote.connection_pool) && connection && !connection.transaction_open?
    end

    def _insert_record(connection, values, returning)
      return super unless values.is_a?(CounterValues) && returning == ['id'] && values.keys.sort == INSERT_COLUMNS
      return super unless connection_pool.active_connection.equal?(connection) && connection.open_transactions == 1 && connection.connected?

      attrs = values.transform_values(&:value_for_database)
      return super unless REQUIRED_INTEGERS.all? { |name| attrs[name].is_a?(Integer) } && OPTIONAL_INTEGERS.all? { |name| attrs[name].nil? || attrs[name].is_a?(Integer) }
      return super unless TIMESTAMPS.all? { |name| attrs[name].is_a?(Time) }

      TIMESTAMPS.each { |name| attrs[name] = attrs[name].getutc.floor(6) }
      id = write_quote_counter(connection, NativeStatusCreationQueries::InsertQuoteTargetStat.variant, attrs.symbolize_keys)
      [id]
    end

    def _update_record(values, constraints)
      return super unless values.is_a?(CounterValues) && constraints.keys == ['id'] && constraints['id'].is_a?(Integer)
      # Let Rails persist extra dirty columns, including validation-time clamps.
      return super unless UPDATE_COLUMNS.include?(values.keys.sort) && !current_scope && !global_current_scope && !default_scopes?

      connection = connection_pool.active_connection
      return super unless connection&.open_transactions == 1 && connection.connected?

      count = values['quotes_count'].value_for_database
      return super unless count.is_a?(Integer)

      query = NativeStatusCreationQueries::UpdateQuoteTargetStat
      binds = { id: constraints['id'], quotes_count: count }
      if values.key?('updated_at')
        time = values['updated_at'].value_for_database
        return super unless time.is_a?(Time)

        binds[:updated_at] = time.getutc.floor(6)
        query = query.variant(:updated_at)
      else
        query = query.variant
      end
      write_quote_counter(connection, query, binds)
    end

    private

    def write_quote_counter(connection, statement, binds)
      connection_pool.with_connection(prevent_permanent_checkout: true) do
        Qsql.source.with(connection_owner: self) { |db| statement.call(db, **binds) }
      end
    rescue PG::Error => e
      raise connection.send(:translate_exception_class, e, statement.sql, [])
    end
  end

  def update_quote_counter_with_native_sql(attributes)
    previous = @native_quote_counter
    @native_quote_counter = true
    update(attributes)
  ensure
    @native_quote_counter = previous
  end

  private

  def attributes_with_values(attribute_names)
    super.tap { |values| values.extend(CounterValues) if @native_quote_counter && instance_of?(StatusStat) }
  end
end
