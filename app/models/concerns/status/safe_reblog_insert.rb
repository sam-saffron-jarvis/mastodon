# frozen_string_literal: true

module Status::SafeReblogInsert
  extend ActiveSupport::Concern

  module NativeValues; end
  module NativeDiscardValues; end

  ID_COLUMNS = %w(account_id conversation_id reblog_of_id).freeze
  TIME_COLUMNS = %w(created_at updated_at).freeze
  BIND_COLUMNS = (ID_COLUMNS + TIME_COLUMNS + ['visibility']).freeze
  FIXED_COLUMNS = {
    'application_id' => nil, 'deleted_at' => nil, 'edited_at' => nil, 'fetched_replies_at' => nil,
    'in_reply_to_account_id' => nil, 'in_reply_to_id' => nil, 'language' => nil, 'local' => true,
    'ordered_media_attachment_ids' => nil, 'poll_id' => nil, 'quote_approval_policy' => 0,
    'reply' => false, 'sensitive' => false, 'spoiler_text' => '', 'text' => '',
    'trendable' => nil, 'uri' => nil, 'url' => nil,
  }.freeze
  INSERT_COLUMNS = (BIND_COLUMNS + FIXED_COLUMNS.keys).sort.freeze
  SCHEMA_COLUMNS = (INSERT_COLUMNS + ['id']).sort.freeze
  DISCARD_COLUMNS = %w(deleted_at updated_at).freeze
  private_constant :NativeValues, :NativeDiscardValues, :ID_COLUMNS, :TIME_COLUMNS, :BIND_COLUMNS,
                   :FIXED_COLUMNS, :INSERT_COLUMNS, :SCHEMA_COLUMNS, :DISCARD_COLUMNS

  # Set on the new boost, not its target. Rails still owns the save and all
  # callbacks; only its next eligible INSERT can use the typed statement.
  attr_writer :native_guarded_reblog_insert

  # Set on the persisted boost before calling discard. Discard::Model still
  # runs the callbacks and save (including its timestamps and dirty tracking).
  attr_writer :native_reblog_discard

  def discard
    return super unless @native_reblog_discard == true

    @native_reblog_discard = false
    return super unless instance_of?(Status) && persisted? && !has_changes_to_save?
    return super unless has_attribute?(:reblog_of_id) && reblog? && has_attribute?(:local) && local?
    return super unless self.class.discard_column.to_s == 'deleted_at'

    @native_reblog_discard_pending = true
    begin
      super
    ensure
      @native_reblog_discard_pending = false
    end
  end

  class_methods do
    # This patch overwrites the built-in ActiveRecord `_insert_record` method to
    # ensure that no reblogs of discarded statuses are created, as this cannot be
    # enforced through DB constraints the same way as reblogs of deleted statuses
    #
    # We redefine the internal method responsible for issuing the `INSERT`
    # statement and replace the `INSERT INTO ... VALUES ...` query with an `INSERT
    # INTO ... SELECT ...` query with a `WHERE deleted_at IS NULL` clause on the
    # reblogged status to ensure consistency at the database level.
    #
    # The code is kept similar to ActiveRecord::Persistence code and calls it
    # directly when we are not handling a reblog.
    #
    # https://github.com/rails/rails/blob/v8.0.2/activerecord/lib/active_record/persistence.rb#L238-L261
    def _insert_record(connection, values, returning)
      return super unless values.is_a?(Hash) && values['reblog_of_id']&.value.present?

      result = if (binds = native_reblog_insert_binds(connection, values, returning))
                 insert_native_reblog(connection, binds)
               else
                 insert_stock_reblog(connection, values, returning)
               end

      # Neither INSERT returns a row if its target is missing or discarded.
      raise Mastodon::Persistence::InvalidForeignKey, "(reblog_of_id)=(#{values['reblog_of_id'].value}) is not present in table \"statuses\"" if result.nil?

      result
    end

    def _compile_reblog_insert(values)
      # This is somewhat equivalent to the following code of ActiveRecord::Persistence:
      # `arel_table.compile_insert(_substitute_values(values))`
      # The main difference is that we use a `SELECT` instead of a `VALUES` clause,
      # which means we have to build the `SELECT` clause ourselves and do a bit more
      # manual work.

      # Instead of using Arel::InsertManager#values, we are going to use Arel::InsertManager#select
      im = Arel::InsertManager.new
      im.into(arel_table)

      binds = []
      reblog_bind = nil
      values.each do |name, attribute|
        attr = arel_table[name]
        bind = predicate_builder.build_bind_attribute(attr.name, attribute.value)

        im.columns << attr
        binds << bind

        reblog_bind = bind if name == 'reblog_of_id'
      end

      im.select(arel_table.where(arel_table[:id].eq(reblog_bind)).where(arel_table[:deleted_at].eq(nil)).project(*binds))

      im
    end

    def _update_record(values, constraints)
      return super unless values.is_a?(NativeDiscardValues)
      return super unless table_name == 'statuses' && primary_key == 'id' && !locking_enabled?
      return super if current_scope || global_current_scope || default_scopes?(all_queries: true)
      return super unless constraints.keys == ['id'] && constraints['id'].is_a?(Integer)
      columns = values.keys.sort
      return super unless (columns == ['deleted_at'] || columns == DISCARD_COLUMNS) && columns_hash['id']&.sql_type == 'bigint'
      return super unless columns.all? { |name| columns_hash[name]&.sql_type == 'timestamp without time zone' }
      return super unless ActiveRecord.default_timezone == :utc && ActiveRecord.query_transformers.empty? && ActiveRecord.db_warnings_action.nil?

      connection = connection_pool.active_connection
      return super unless connection.is_a?(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter) && connection.open_transactions == 1
      return super unless connection.default_timezone == :utc && !connection.preventing_writes?

      statement = if columns.size == 2
                    NativeReblogWriteQueries::DiscardBoost.variant(:updated_at)
                  else
                    NativeReblogWriteQueries::DiscardBoost.variant
                  end
      return super unless Qsql.source.is_a?(Qsql::Rails::Source) && statement.compiled?

      binds = columns.to_h { |name| [name.to_sym, values.fetch(name).value_for_database] }
      return super unless binds.values.all? { |time| time.is_a?(Time) }

      # Return the affected-row count, including zero. Rails uses it to decide
      # whether to fire after_update_commit, not whether discard returns true.
      binds.transform_values! { |time| time.getutc.floor(6) }
      execute_native_reblog_write(connection, statement, binds.merge(id: constraints['id']))
    end

    private

    def native_reblog_insert_binds(connection, values, returning)
      return unless values.is_a?(NativeValues) && returning == ['id']
      return unless connection.is_a?(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter) && connection.use_insert_returning?
      return unless connection_pool.active_connection.equal?(connection) && connection.open_transactions == 1
      return unless Conversation.connection_pool.equal?(connection_pool) && !connection.preventing_writes?
      return unless ActiveRecord.default_timezone == :utc && connection.default_timezone == :utc
      return unless ActiveRecord.query_transformers.empty? && ActiveRecord.db_warnings_action.nil?
      return unless Qsql.source.is_a?(Qsql::Rails::Source) && NativeReblogWriteQueries::InsertGuarded.compiled?
      return unless native_reblog_insert_schema? && !prefetch_primary_key?

      # Explicit IDs (including backdated Snowflakes), partial inserts and
      # unexpected callback-provided attributes stay on the stock guard.
      return unless values.keys.sort == INSERT_COLUMNS && FIXED_COLUMNS.all? { |name, expected| values.fetch(name).value_for_database == expected }

      binds = BIND_COLUMNS.to_h { |name| [name.to_sym, values.fetch(name).value_for_database] }
      return unless ID_COLUMNS.all? { |name| binds[name.to_sym].is_a?(Integer) } && binds[:visibility].is_a?(Integer)
      return unless TIME_COLUMNS.all? { |name| binds[name.to_sym].is_a?(Time) }

      # Match Rails' microsecond truncation rather than rounding the SQL bind.
      TIME_COLUMNS.each { |name| binds[name.to_sym] = binds[name.to_sym].getutc.floor(6) }
      binds
    end

    def native_reblog_insert_schema?
      table_name == 'statuses' && primary_key == 'id' && column_names.sort == SCHEMA_COLUMNS &&
        columns_hash.fetch('id').default_function == "timestamp_id('statuses'::text)" &&
        (ID_COLUMNS + ['id']).all? { |name| columns_hash.fetch(name).sql_type == 'bigint' } &&
        columns_hash.fetch('visibility').sql_type == 'integer' &&
        TIME_COLUMNS.all? { |name| columns_hash.fetch(name).sql_type == 'timestamp without time zone' }
    end

    def insert_native_reblog(connection, binds)
      id = execute_native_reblog_write(connection, NativeReblogWriteQueries::InsertGuarded, binds)
      [id] unless id.nil?
    end

    def execute_native_reblog_write(connection, statement, binds)
      # Use the existing Rails lease and transaction, never the direct pool.
      # The Rails source invalidates query caches; mirror the adapter's write
      # bookkeeping and exception handling without allowing retries.
      connection.mark_transaction_written
      connection_pool.with_connection(prevent_permanent_checkout: true) do
        connection.send(:with_raw_connection, allow_retry: false) do
          Qsql.source.with(connection_owner: self) do |db|
            statement.call(db.unprepared, **binds).tap { connection.send(:verified!) }
          end
        rescue Mastodon::Persistence::ReadOnlyError => e
          # Preserve Rails' SQLSTATE mapping for server-side read-only errors.
          raise e.cause, cause: nil if e.cause.is_a?(PG::ReadOnlySqlTransaction)

          raise
        end
      end
    end

    def insert_stock_reblog(connection, values, returning)
      key = primary_key
      key_value = nil
      if prefetch_primary_key? && key
        values[key] ||= begin
          key_value = next_sequence_value
          _default_attributes[key].with_cast_value(key_value)
        end
      end

      connection.insert(_compile_reblog_insert(values), "#{self} Create", key || false, key_value, returning: returning)
    end
  end

  private

  def attributes_with_values(attribute_names)
    super.tap do |values|
      if @native_guarded_reblog_insert == true && instance_of?(Status) && new_record?
        @native_guarded_reblog_insert = false
        values.extend(NativeValues)
      elsif @native_reblog_discard_pending && values.key?('deleted_at')
        @native_reblog_discard_pending = false
        values.extend(NativeDiscardValues)
      end
    end
  end
end
