# frozen_string_literal: true

module Mention::NativeQuoteAccess
  extend ActiveSupport::Concern

  AR_VERSION = Gem::Version.new('8.1.4.1')
  EXISTS_SQL = 'SELECT 1 AS one FROM "mentions" WHERE "mentions"."account_id" = $1 AND "mentions"."status_id" = $2 LIMIT $3'
  EXISTS_NAME = 'Mention Exists?'
  INSERT_COLUMNS = %w(account_id created_at silent status_id updated_at).freeze
  INTEGER_RESULT = [(defined?(ActiveRecord::Type::Integer) ? ActiveRecord::Type::Integer.new(limit: 4) : ActiveModel::Type::Integer.new(limit: 4))].freeze
  VISIBILITY_NEUTRAL_OPTIONS = /\A(?:-c (?:lock_timeout=\d+|statement_timeout=\d+|jit=(?:on|off))(?:\s+|\z))*\z/

  module InsertValues; end

  module ExistenceQuery
    def exists?(conditions = :none)
      return super unless conditions == :none

      result = Mention::NativeQuoteAccess.exists_on_lease(self)
      result.nil? ? super : result
    end
  end

  private_constant :AR_VERSION, :EXISTS_SQL, :EXISTS_NAME, :INSERT_COLUMNS, :INTEGER_RESULT, :VISIBILITY_NEUTRAL_OPTIONS, :InsertValues, :ExistenceQuery

  def self.create_standalone(mentions, quotee, status_id:, quoted_account_id:)
    source = Qsql.direct_source
    return unless HomeTimelineDatabase.direct_available? && source.instance_of?(Qsql::Rails::DirectSource) && source.writes_validated?
    return if Rails.application.config.qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1'

    pool = Mention.connection_pool
    return unless standalone_pool?(pool) && stock_create_callbacks?
    return unless mentions.is_a?(ActiveRecord::Associations::CollectionProxy) && mentions.model == Mention

    association = mentions.proxy_association
    status = association.owner
    return unless stock_collections?(association, status, quotee)
    return unless status.id == status_id && quotee.id == quoted_account_id

    key = validation_key(quotee.id, status.id)
    return unless key

    grants = Rails.application.config.x.qsql_direct_write_grants.fetch(:quote_silent_access)
    source.with(connection_owner: Mention, allowed_writes: grants) do |db|
      pg = db.pg
      next if pool.active_connection? || pg.finished? || pg.status != PG::CONNECTION_OK || pg.transaction_status != PG::PQTRANS_IDLE || db.pipeline?

      persist_standalone(db, pool, association, quotee, key)
    end
  end

  def self.standalone_pool?(pool)
    return false unless pool.equal?(ActiveRecord::Base.connection_pool) && pool.equal?(Account.connection_pool)
    return false unless pool.db_config.name == 'primary' && pool.db_config.adapter == 'postgresql'
    return false if pool.active_connection? || pool.db_config.replica? || pool.connection_descriptor.current_preventing_writes || pool.pool_transaction_isolation_level
    return false if ActiveRecord.default_transaction_isolation_level || ActiveRecord.disable_prepared_statements || ActiveSupport::IsolatedExecutionState[:active_record_prepared_statements_disabled_cache].present?

    config = pool.db_config.configuration_hash
    pool.db_config.adapter_class.type_cast_config_to_boolean(config.fetch(:prepared_statements, true)) &&
      config.values_at(:schema_search_path, :schema_order, :variables, :options, :service).all?(&:blank?) && config[:default_timezone].nil? &&
      ENV['PGSERVICE'].blank? && VISIBILITY_NEUTRAL_OPTIONS.match?(ENV['PGOPTIONS'].to_s)
  end

  def self.stock_create_callbacks?
    return false unless Mention.send(:schema_loaded?) && Mention.primary_key == 'id' && Mention.record_timestamps && !Mention.partial_inserts?
    return false unless Mention.column_names.sort == (INSERT_COLUMNS + ['id']).sort && Mention.readonly_attributes.empty?
    return false if Mention.has_query_constraints? || ActiveRecord::Suppressor.registry[Mention.name]

    # Only the two loaded, persisted parents and the stock uniqueness probe
    # can participate. A customized validation or save belongs to Rails.
    return false unless %i(initialize before_commit commit rollback).all? { |event| Mention.__callbacks[event].empty? }
    return false unless Mention._validation_callbacks.map(&:filter) == [:normalize_changed_in_place_attributes] && Mention.normalized_attributes.empty? && Mention.encrypted_attributes.blank?
    return false unless Mention._save_callbacks.map(&:filter) == %i(autosave_associated_records_for_account autosave_associated_records_for_status)
    return false unless Mention._create_callbacks.map(&:filter) == [:autosave_associated_records_for_notification]

    encryption_check, account, status, pair, extra = Mention._validate_callbacks.map(&:filter)
    return false unless encryption_check == :cant_modify_encrypted_attributes_when_frozen && pair && !extra

    parents_are_required = [account, status].zip(%i(account status)).all? do |validator, name|
      validator.instance_of?(ActiveRecord::Validations::PresenceValidator) && validator.attributes == [name] && validator.options.except(:if) == { message: :required }
    end
    parents_are_required && pair.instance_of?(Mention::UniquenessValidator) && pair.attributes == [:account_id] && pair.options == { scope: :status_id }
  end

  def self.stock_collections?(association, status, quotee)
    return false unless association.instance_of?(ActiveRecord::Associations::HasManyAssociation) && association.reflection.name == :mentions
    return false unless status.instance_of?(Status) && status.local? && status.method(:mentions).owner.equal?(Status.send(:generated_association_methods))
    return false unless [status, quotee].all? do |record|
      record.persisted? && !record.frozen? && !record.marked_for_destruction? && !record.strict_loading? && record.id.is_a?(Integer) && record.id == record.id_in_database &&
        !record.class.current_scope && !record.class.global_current_scope
    end
    return false unless association.reflection.equal?(Status.reflect_on_association(:mentions)) && association.reflection.options == { dependent: :destroy, inverse_of: :status }
    return false unless Mention.reflect_on_association(:status).options.empty? && Mention.reflect_on_association(:account).options == { inverse_of: :mentions }
    return false unless Account.reflect_on_association(:mentions)&.options == { dependent: :destroy, inverse_of: :account }

    [[Status, 'status_id'], [Account, 'account_id']].all? do |model, foreign_key|
      reflection = model.reflect_on_association(:mentions)
      reflection.macro == :has_many && reflection.klass == Mention && !reflection.has_scope? &&
        reflection.foreign_key == foreign_key && reflection.active_record_primary_key == 'id' &&
        %i(before_add_for_mentions after_add_for_mentions).none? { |callback| model.respond_to?(callback) && model.public_send(callback).present? }
    end
  end

  def self.validation_key(account_id, status_id)
    # Same equality binds, SQL and limit as Rails' stock uniqueness validator.
    relation = Mention.unscoped.where(account_id:, status_id:)
    query = relation.send(:construct_relation_for_exists, :none)
    collector = Arel::Collectors::Composite.new(Arel::Collectors::SQLString.new, Arel::Collectors::Bind.new)
    collector.retryable = collector.preparable = true
    sql, binds = Arel::Visitors::PostgreSQL.new(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter).compile(query.arel.ast, collector)
    [sql, binds] if sql == EXISTS_SQL && binds.map(&:value_for_database) == [account_id, status_id, 1]
  end

  def self.persist_standalone(db, pool, association, quotee, key)
    status_id = association.owner.id
    draft = Mention.new(account: quotee, silent: true) do |mention|
      mention.status_id = status_id
      association.set_inverse_instance(mention)
    end

    cache = pool.query_cache
    if cache[key]&.rows&.one?
      # Like Rails' lazy transaction, a cached validation hit needs no BEGIN.
      reject_duplicate!(draft)
    end

    draft.send(:remember_transaction_record_state)
    remembered = true
    transaction_started = committing = false
    db.transaction do
      transaction_started = true
      # The admitted association cannot be DISTINCT. Use Rails' target hook
      # without leasing an adapter merely to compile its has-many scope.
      association.send(:replace_on_target, draft, false, replace: false) do
        result = cache.compute_if_absent(key) do
          rows = NativeStatusCreationQueries::QuoteSilentMentionExists.call(db, account_id: quotee.id, status_id:, limit: 1)
          ActiveRecord::Result.new(['one'], rows, INTEGER_RESULT, affected_rows: rows.size)
        end
        reject_duplicate!(draft) if result.rows.one?

        clear_query_cache(pool)
        draft.send(:insert_standalone_quote_access!, db)
      end
      committing = true
    end
    draft.committed!(should_run_callbacks: false)
    draft
  rescue Exception => e
    if remembered
      if committing && e.is_a?(Mastodon::Persistence::ConnectionFailed)
        # Rails leaves the saved record and target alone when COMMIT loses its
        # connection. Report the error, but never replay the INSERT.
        draft.send(:clear_transaction_record_state)
      else
        clear_query_cache(pool) if transaction_started
        draft.rolledback!(force_restore_state: true, should_run_callbacks: false)
      end
    end
    raise
  end

  def self.reject_duplicate!(draft)
    draft.errors.add(:account_id, :taken, value: draft.account_id)
    raise Mastodon::Persistence::RecordInvalid, draft
  end

  def self.clear_query_cache(pool)
    ActiveRecord::Base.clear_query_caches_for_current_thread if pool.dirties_query_cache
  end

  private_class_method :standalone_pool?, :stock_create_callbacks?, :stock_collections?, :validation_key, :persist_standalone, :reject_duplicate!, :clear_query_cache

  def self.validation_relation(relation)
    relation.extend(ExistenceQuery)
  end

  def self.exists_on_lease(relation)
    return unless relation.model == Mention && relation.limit_value != 0 && !relation.skip_query_cache_value && !relation.eager_loading?

    pool = Mention.connection_pool
    connection = pool.active_connection
    return unless connection&.open_transactions == 1 && connection.prepared_statements

    # Derive the stock key from the validator's own relation. The lookup can
    # hit a prior stock cache entry, and stock reads can hit ours.
    query = relation.send(:construct_relation_for_exists, :none)
    sql, binds, preparable, allow_retry = connection.send(:to_sql_and_binds, query.arel)
    return unless sql == EXISTS_SQL && binds.size == 3

    account_id, status_id, limit = binds.map(&:value_for_database)
    return unless account_id.is_a?(Integer) && status_id.is_a?(Integer) && limit == 1

    read = lambda do
      typed_exists_result(pool, connection, account_id, status_id) ||
        connection.send(:select, sql, EXISTS_NAME, binds, prepare: preparable, allow_retry:)
    end
    result = connection.query_cache_enabled ? connection.send(:cache_sql, sql, EXISTS_NAME, binds, &read) : read.call
    result.rows.size == 1
  end

  def self.typed_exists_result(pool, connection, account_id, status_id)
    return unless connection.connected?

    pool.with_connection(prevent_permanent_checkout: true) do
      Qsql.source.with(connection_owner: Mention) do |db|
        pg = db.pg
        next if pg.finished? || pg.status != PG::CONNECTION_OK || pg.transaction_status != PG::PQTRANS_INTRANS || pg.pipeline_status != PG::PQ_PIPELINE_OFF

        rows = NativeStatusCreationQueries::QuoteSilentMentionExists.call(db, account_id:, status_id:, limit: 1)
        type = connection.send(:get_oid_type, 23, -1, 'one') # PostgreSQL int4 literal
        ActiveRecord::Result.new(['one'], rows, [type].freeze, affected_rows: rows.size)
      end
    end
  rescue PG::Error => e
    raise connection.send(:translate_exception_class, e, EXISTS_SQL, [])
  end
  private_class_method :typed_exists_result

  class_methods do
    def native_quote_access_available?
      return false unless ActiveRecord.gem_version == AR_VERSION && ActiveRecord.query_transformers.empty? && ActiveRecord.default_timezone == :utc
      return false if DatabaseHelper.replica_enabled? || table_name != 'mentions' || current_role != :writing || current_preventing_writes || current_shard != :default
      return false if current_scope || global_current_scope || default_scopes?

      pool = connection_pool
      pool.equal?(Status.connection_pool) && pool.equal?(Quote.connection_pool) && !pool.active_connection&.transaction_open?
    end

    def _insert_record(connection, values, returning)
      return super unless values.is_a?(InsertValues) && returning == ['id'] && connection.open_transactions == 1
      return super unless connection_pool.active_connection.equal?(connection) && connection.connected?
      return super unless values.keys.sort == INSERT_COLUMNS && values['silent'].value_for_database == true

      account_id, status_id, created_at, updated_at = values.values_at('account_id', 'status_id', 'created_at', 'updated_at').map(&:value_for_database)
      return super unless account_id.is_a?(Integer) && status_id.is_a?(Integer) && created_at.is_a?(Time) && updated_at.is_a?(Time)

      insert_quote_access(connection, account_id:, status_id:, created_at: created_at.getutc.floor(6), updated_at: updated_at.getutc.floor(6))
    end

    private

    def insert_quote_access(connection, **binds)
      statement = NativeStatusCreationQueries::InsertQuoteSilentMention
      id = connection_pool.with_connection(prevent_permanent_checkout: true) do
        Qsql.source.with(connection_owner: self) { |db| statement.call(db, **binds) }
      end
      [id]
    rescue PG::Error => e
      # Let the association transaction roll back first. Quote retains its
      # stock rescue for the unique-index race; no other error retries a write.
      raise connection.send(:translate_exception_class, e, statement.variant.sql, [])
    end
  end

  attr_writer :native_quote_silent_access

  def native_quote_silent_access?
    @native_quote_silent_access == true && instance_of?(Mention) && new_record? && silent?
  end

  private

  def insert_standalone_quote_access!(db)
    time = Time.now.utc
    self.created_at = self.updated_at = time
    timestamp = time.floor(6)
    id = NativeStatusCreationQueries::InsertQuoteSilentMention.call(db, account_id:, status_id:, created_at: timestamp, updated_at: timestamp)
    raise Mastodon::Persistence::RecordNotSaved.new('Quote access INSERT returned no ID', self) unless id

    self.id = id
    @new_record = false
    @previously_new_record = true
    changes_applied
  end

  def attributes_with_values(attribute_names)
    super.tap { |values| values.extend(InsertValues) if native_quote_silent_access? }
  end
end
