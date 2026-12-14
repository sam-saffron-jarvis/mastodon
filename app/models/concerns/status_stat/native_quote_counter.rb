# frozen_string_literal: true

module StatusStat::NativeQuoteCounter
  extend ActiveSupport::Concern

  AR_VERSION = Gem::Version.new('8.1.4.1')
  module CounterValues; end
  UPDATE_COLUMNS = [%w(quotes_count), %w(quotes_count updated_at)].freeze
  REQUIRED_INTEGERS = %w(favourites_count quotes_count reblogs_count replies_count status_id).freeze
  OPTIONAL_INTEGERS = %w(untrusted_favourites_count untrusted_reblogs_count).freeze
  TIMESTAMPS = %w(created_at updated_at).freeze
  INSERT_COLUMNS = (REQUIRED_INTEGERS + OPTIONAL_INTEGERS + TIMESTAMPS).sort.freeze
  COLUMNS = (INSERT_COLUMNS + ['id']).sort.freeze
  private_constant :AR_VERSION, :CounterValues, :UPDATE_COLUMNS, :REQUIRED_INTEGERS, :OPTIONAL_INTEGERS, :TIMESTAMPS, :INSERT_COLUMNS, :COLUMNS

  included do
    @standalone_quote_counter_callbacks = %i(initialize find validation validate save create update before_commit commit rollback).index_with do |event|
      get_callbacks(event).to_a.freeze
    end.freeze
  end

  def self.insert_statement(values)
    return unless values.keys.sort == INSERT_COLUMNS

    attrs = values.transform_values(&:value_for_database)
    return unless REQUIRED_INTEGERS.all? { |name| attrs[name].is_a?(Integer) } && OPTIONAL_INTEGERS.all? { |name| attrs[name].nil? || attrs[name].is_a?(Integer) }
    return unless TIMESTAMPS.all? { |name| attrs[name].is_a?(Time) }

    TIMESTAMPS.each { |name| attrs[name] = attrs[name].getutc.floor(6) }
    [NativeStatusCreationQueries::InsertQuoteTargetStat.variant, attrs.symbolize_keys]
  end

  def self.update_statement(values, constraints)
    return unless constraints.keys == ['id'] && constraints['id'].is_a?(Integer) && UPDATE_COLUMNS.include?(values.keys.sort)

    count = values['quotes_count'].value_for_database
    return unless count.is_a?(Integer)

    query = NativeStatusCreationQueries::UpdateQuoteTargetStat
    binds = { id: constraints['id'], quotes_count: count }
    if values.key?('updated_at')
      time = values['updated_at'].value_for_database
      return unless time.is_a?(Time)

      binds[:updated_at] = time.getutc.floor(6)
      query = query.variant(:updated_at)
    else
      query = query.variant
    end
    [query, binds]
  end

  class_methods do
    def native_quote_counter_available?
      return false unless ordinary_quote_counter_model?

      pool = connection_pool
      connection = pool.active_connection
      pool.equal?(Status.connection_pool) && pool.equal?(Quote.connection_pool) && connection && !connection.transaction_open?
    end

    def standalone_quote_counter_enabled?
      ENV['QSQL_QUOTE_STANDALONE_COUNTER_EXPERIMENT'] == '1' || HomeTimelineDatabase.default_quote_creation_enabled?
    end

    def try_standalone_quote_counter(status)
      return unless standalone_quote_counter_available? && ordinary_quote_counter_target?(status)

      association = status.association(:status_stat)
      return unless association.instance_of?(ActiveRecord::Associations::HasOneAssociation) && association.klass == self &&
                    !association.reflection.has_scope? && association.reflection.options == { inverse_of: :status, dependent: nil }

      stat = association.target
      cold = !association.loaded?
      if cold
        return if stat || !NativeQuoteCreationReads.target_stat_query_cache_safe?(connection_pool)
      elsif stat && !ordinary_quote_counter_record?(stat, status)
        return
      end

      grants = Rails.application.config.x.qsql_direct_write_grants.fetch(:quote_counter)
      Qsql.direct_source.with(connection_owner: self, allowed_writes: grants) do |db|
        pg = db.pg
        next if db.pipeline? || pg.finished? || pg.status != PG::CONNECTION_OK || pg.transaction_status != PG::PQTRANS_IDLE || pg.pipeline_status != PG::PQ_PIPELINE_OFF || connection_pool.active_connection?
        if cold
          next unless NativeQuoteCreationReads.load_target_stat(status, direct_db: db)

          stat = association.target
          next if stat && !ordinary_quote_counter_record?(stat, status)
        end
        unless stat
          # The association has a known miss. Its stock build would borrow a
          # Rails adapter to construct the unscoped has-one relation.
          stat = new(status_id: status.id)
          association.set_inverse_instance(stat)
          association.target = stat
        end
        [stat.update_standalone_quote_counter(db)]
      end
    end

    def _insert_record(connection, values, returning)
      return super unless values.is_a?(CounterValues) && returning == ['id']
      return super unless connection_pool.active_connection.equal?(connection) && connection.open_transactions == 1 && connection.connected?

      query, binds = StatusStat::NativeQuoteCounter.insert_statement(values)
      return super unless query

      [write_quote_counter(connection, query, binds)]
    end

    def _update_record(values, constraints)
      return super unless values.is_a?(CounterValues) && !current_scope && !global_current_scope && !default_scopes?

      connection = connection_pool.active_connection
      return super unless connection&.open_transactions == 1 && connection.connected?

      query, binds = StatusStat::NativeQuoteCounter.update_statement(values, constraints)
      return super unless query

      write_quote_counter(connection, query, binds)
    end

    private

    def ordinary_quote_counter_model?
      !DatabaseHelper.replica_enabled? && ActiveRecord.default_timezone == :utc && current_role == :writing && !current_preventing_writes && current_shard == :default &&
        table_name == 'status_stats' && !current_scope && !global_current_scope && !default_scopes?
    end

    def standalone_quote_counter_available?
      return false unless standalone_quote_counter_enabled? && ordinary_quote_counter_model? && HomeTimelineDatabase.direct_available?
      return false unless ActiveRecord.gem_version == AR_VERSION && ActiveRecord.query_transformers.empty? && ActiveRecord.default_transaction_isolation_level.nil?
      return false unless Qsql.direct_source.instance_of?(Qsql::Rails::DirectSource) && Qsql.direct_source.writes_validated?
      return false if Rails.application.config.qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1' || ActiveRecord::Suppressor.registry[name]
      return false unless schema_loaded? && @primary_key == 'id' && column_names.sort == COLUMNS && columns.select(&:auto_populated?).map(&:name) == ['id']
      return false unless record_timestamps && partial_updates? && !partial_inserts? && !scope_attributes? && !has_query_constraints? && !locking_enabled? && readonly_attributes.empty?
      return false unless @standalone_quote_counter_callbacks.all? { |event, callbacks| get_callbacks(event).to_a == callbacks }

      inverse = _reflect_on_association(:status)
      return false unless inverse && !inverse.has_scope? && inverse.options == { inverse_of: :status_stat }

      pool = connection_pool
      pool.equal?(Quote.connection_pool) && pool.equal?(Status.connection_pool) && !pool.active_connection? && !pool.pool_transaction_isolation_level
    end

    def ordinary_quote_counter_target?(status)
      status.instance_of?(Status) && status.persisted? && !status.marked_for_destruction? && !status.strict_loading? && !status.frozen? &&
        status.id.is_a?(Integer) && !status.has_changes_to_save? && status.method(:status_stat).owner == Status && status.method(:quotes_count).owner == Status &&
        !Status.current_scope && !Status.global_current_scope && !Status.default_scopes?(all_queries: true)
    end

    def ordinary_quote_counter_record?(stat, status)
      stat.instance_of?(StatusStat) && stat.standalone_quote_counter_record?(status)
    end

    def write_quote_counter(connection, statement, binds)
      connection_pool.with_connection(prevent_permanent_checkout: true) do
        Qsql.source.with(connection_owner: self) { |db| statement.call(db, **binds) }
      end
    rescue PG::Error => e
      raise connection.send(:translate_exception_class, e, statement.sql, [])
    end
  end

  def standalone_quote_counter_record?(status)
    return false if frozen? || readonly? || destroyed? || marked_for_destruction? || @_start_transaction_state || !singleton_methods.empty?
    return false unless COLUMNS.all? { |column| has_attribute?(column) } && status_id == status.id && association_cached?(:status)

    inverse = association(:status)
    return false unless inverse.loaded? && !inverse.stale_target? && inverse.target.equal?(status)
    return id.nil? && changed_attribute_names_to_save == ['status_id'] if new_record?
    return false unless id.is_a?(Integer) && !has_changes_to_save?

    # Validation can produce extra dirty columns. Leave those updates wholly
    # to Rails, before any sidecar write or validation changes the record.
    [untrusted_favourites_count, untrusted_reblogs_count].all? { |count| count.nil? || count.between?(0, StatusStat::MAX_UNTRUSTED_COUNT) }
  end

  def update_quote_counter_with_native_sql(attributes)
    previous = @native_quote_counter
    @native_quote_counter = true
    update(attributes)
  ensure
    @native_quote_counter = previous
  end

  def update_standalone_quote_counter(db)
    remember_transaction_record_state
    @standalone_quote_counter_db = db
    updated = update(quotes_count: quotes_count + 1)
    if updated
      committed!(should_run_callbacks: false)
    else
      rolledback!(force_restore_state: true, should_run_callbacks: false)
    end
    updated
  rescue Mastodon::Persistence::Rollback
    rolledback!(force_restore_state: true, should_run_callbacks: false)
    nil
  rescue Exception
    rolledback!(force_restore_state: true, should_run_callbacks: false)
    raise
  ensure
    @standalone_quote_counter_db = nil
  end

  def with_transaction_returning_status
    return super unless @standalone_quote_counter_db

    @_last_transaction_return_status = yield
  end

  private

  def create_or_update(**)
    db = @standalone_quote_counter_db
    return super unless db

    ready_to_commit = false
    db.transaction do
      super.tap do |saved|
        raise Mastodon::Persistence::Rollback unless saved

        ready_to_commit = true
      end
    end
  rescue Mastodon::Persistence::ConnectionFailed
    # Do not rewind Rails' saved attributes if COMMIT acknowledgement is lost.
    clear_transaction_record_state if ready_to_commit
    raise
  end

  def current_time_from_proper_timezone
    @standalone_quote_counter_db ? Time.now.utc : super
  end

  def _update_row(attribute_names, attempted_action = 'update')
    return super unless @standalone_quote_counter_db

    write_standalone_quote_counter(*StatusStat::NativeQuoteCounter.update_statement(attributes_with_values(attribute_names), _query_constraints_hash))
  end

  # Rails' insert leaf always calls with_connection to resolve the RETURNING
  # columns. For the admitted schema we know it only returns id. Keep the
  # timestamp, create callbacks and dirty tracking in their usual order.
  def _create_record
    return super unless @standalone_quote_counter_db

    _run_create_callbacks do
      now = current_time_from_proper_timezone
      all_timestamp_attributes_in_model.each { |name| _write_attribute(name, now) unless _read_attribute(name) }
      values = attributes_with_values(attributes_for_create(attribute_names_for_partial_inserts))
      self.id = write_standalone_quote_counter(*StatusStat::NativeQuoteCounter.insert_statement(values))
      @new_record = false
      @previously_new_record = true
      changes_applied
      id
    end
  end

  def write_standalone_quote_counter(statement = nil, binds = nil)
    pool = StatusStat.connection_pool
    raise Qsql::Error, 'Unexpected standalone quote counter write shape' unless statement && !pool.active_connection?

    ActiveRecord::Base.clear_query_caches_for_current_thread if pool.dirties_query_cache
    statement.call(@standalone_quote_counter_db, **binds)
  end

  def attributes_with_values(attribute_names)
    super.tap { |values| values.extend(CounterValues) if @native_quote_counter && instance_of?(StatusStat) }
  end
end
