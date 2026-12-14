# frozen_string_literal: true

module Quote::NativeAcceptance
  extend ActiveSupport::Concern

  AR_VERSION = Gem::Version.new('8.1.4.1')

  module AcceptanceValues; end
  private_constant :AR_VERSION, :AcceptanceValues

  def self.acceptance_statement(values, constraints)
    return unless constraints.keys == ['id'] && constraints['id'].is_a?(Integer)
    return unless [%w(state), %w(state updated_at)].include?(values.keys.sort) && values['state'].value_for_database == 1

    query = NativeStatusCreationQueries::AcceptPendingQuote
    binds = { id: constraints['id'] }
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
    def _update_record(values, constraints)
      return super unless values.is_a?(AcceptanceValues)
      return super unless table_name == 'quotes' && !current_scope && !global_current_scope && !default_scopes?(all_queries: true)

      connection = connection_pool.active_connection
      return super unless connection&.open_transactions == 1 && connection.connected?

      query, binds = Quote::NativeAcceptance.acceptance_statement(values, constraints)
      return super unless query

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

  # update! and save! both pass through this wrapper. Keep their validation,
  # assignment and save callbacks, but do not lease a Rails adapter for them.
  def with_transaction_returning_status
    return super unless @standalone_quote_acceptance_db

    @_last_transaction_return_status = yield
  end

  private

  def try_standalone_quote_acceptance
    return false unless standalone_quote_acceptance_available?

    source = Qsql.direct_source
    grants = Rails.application.config.x.qsql_direct_write_grants.fetch(:quote_acceptance)
    pool = Quote.connection_pool
    saved = source.with(connection_owner: Quote, allowed_writes: grants) do |db|
      pg = db.pg
      next false if pg.finished? || pg.status != PG::CONNECTION_OK || pg.transaction_status != PG::PQTRANS_IDLE || db.pipeline? || pool.active_connection?

      save_standalone_quote_acceptance!(db)
      true
    end
    return false unless saved

    # The counter belongs to the original update-commit callback. Run it only
    # after COMMIT and after releasing the acceptance writer lease.
    if trigger_transactional_callbacks?
      # With the separate counter opt-in, the callback owns any Rails
      # fallback; do not acquire an adapter just to enter the callback.
      if StatusStat.standalone_quote_counter_enabled?
        committed!
      else
        Quote.with_connection { committed! }
      end
    else
      committed!(should_run_callbacks: false)
    end
    true
  end

  def save_standalone_quote_acceptance!(db)
    remember_transaction_record_state
    @standalone_quote_acceptance_db = db
    update!(state: :accepted)
  rescue Exception
    rolledback!(force_restore_state: true, should_run_callbacks: false)
    raise
  ensure
    @standalone_quote_acceptance_db = nil
  end

  def standalone_quote_acceptance_available?
    return false unless ENV['QSQL_QUOTE_STANDALONE_ACCEPTANCE_EXPERIMENT'] == '1' || HomeTimelineDatabase.default_quote_creation_enabled?
    return false unless HomeTimelineDatabase.direct_available?
    return false unless Qsql.source.instance_of?(Qsql::Rails::Source) && Qsql.direct_source.instance_of?(Qsql::Rails::DirectSource) && Qsql.direct_source.writes_validated?
    return false if Rails.application.config.qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1'
    return false unless ActiveRecord.gem_version == AR_VERSION && ActiveRecord.query_transformers.empty? && ActiveRecord.default_transaction_isolation_level.nil?
    return false unless Quote.table_name == 'quotes' && Quote.primary_key == 'id' && Quote.partial_updates? && id.is_a?(Integer)
    return false if Quote.locking_enabled? || Quote.has_query_constraints? || Quote.readonly_attributes.intersect?(%w(state updated_at))
    return false if ActiveRecord::Suppressor.registry[Quote.name] || @_start_transaction_state || @standalone_quote_acceptance_db
    return false unless singleton_methods.empty? && stock_acceptance_callbacks? && !association_cached?(:notification)
    return false unless %i(status_id quoted_status_id account_id quoted_account_id updated_at).all? { |name| has_attribute?(name) }

    pool = Quote.connection_pool
    return false unless pool.equal?(ActiveRecord::Base.connection_pool) && pool.equal?(Account.connection_pool) && pool.db_config.name == 'primary' && pool.db_config.adapter == 'postgresql'
    return false if pool.active_connection? || pool.db_config.replica? || pool.connection_descriptor.current_preventing_writes || pool.pool_transaction_isolation_level
    return false if pool.db_config.configuration_hash.values_at(:default_timezone, :schema_search_path, :schema_order, :variables, :options, :service).any?(&:present?)

    standalone_quote_status?(:status, status_id, account_id) && standalone_quote_status?(:quoted_status, quoted_status_id, quoted_account_id)
  end

  def standalone_quote_status?(name, status_id, owner_id)
    target = standalone_quote_loaded_target(self, name)
    return false unless target.instance_of?(Status) && target.persisted? && target.id == status_id && target.has_attribute?(:account_id)

    owner = standalone_quote_loaded_target(target, :account)
    owner.instance_of?(Account) && owner.persisted? && owner.has_attribute?(:domain) && owner.local? && owner.id == owner_id && owner.id == target.account_id
  end

  def standalone_quote_loaded_target(record, name)
    return unless record.association_cached?(name)

    association = record.association(name)
    association.target if association.loaded? && !association.stale_target?
  end

  # The stock validations have finished by this point. Keep the real Rails
  # save/update stack inside the row transaction, including changes_applied
  # before COMMIT. There are no other admitted writes in those callbacks.
  def create_or_update(**)
    db = @standalone_quote_acceptance_db
    return super unless db

    ready_to_commit = false
    db.transaction do
      super.tap do |saved|
        raise Mastodon::Persistence::RecordNotSaved.new('Failed to save the record', self) unless saved

        ready_to_commit = true
      end
    end
  rescue Mastodon::Persistence::ConnectionFailed
    # Rails also leaves the saved attributes alone when COMMIT loses its
    # connection. Propagate the error without replay or any commit effects.
    clear_transaction_record_state if ready_to_commit
    raise
  end

  def current_time_from_proper_timezone
    # The admitted pool uses UTC, just as in Rails' timestamp hook. Do not
    # borrow its adapter merely to ask for the timezone.
    @standalone_quote_acceptance_db ? Time.now.utc : super
  end

  def _update_row(attribute_names, attempted_action = 'update')
    db = @standalone_quote_acceptance_db
    return super unless db

    query, binds = Quote::NativeAcceptance.acceptance_statement(attributes_with_values(attribute_names), _query_constraints_hash)
    pool = Quote.connection_pool
    raise Qsql::Error, 'Unexpected standalone quote acceptance write shape' unless query && !pool.active_connection?

    ActiveRecord::Base.clear_query_caches_for_current_thread if pool.dirties_query_cache
    query.call(db, **binds)
  end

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
