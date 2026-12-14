# frozen_string_literal: true

# Bridge only the standalone Follow validator's ordinary pair SELECT. The
# validator itself and its error reporting remain Active Record's.
module NativeFollowPairValidation
  AR_VERSION = Gem::Version.new('8.1.4.1')
  EXISTS_SQL = 'SELECT 1 AS one FROM "follows" WHERE "follows"."account_id" = $1 AND "follows"."target_account_id" = $2 LIMIT $3'
  EXISTS_NAME = 'Follow Exists?'
  FALLBACK = Object.new.freeze
  DirectProof = Data.define(:model, :pool, :attribute_types, :session, :integer_type)

  # The inherited validator still calls scope_relation, exists?, and adds
  # the actual validation error. The plain bigint equality doesn't need an
  # adapter to construct its Arel node (verified against Rails at boot).
  if defined?(ActiveRecord::Validations::UniquenessValidator)
    class UnleasedValidator < ActiveRecord::Validations::UniquenessValidator
      private

      def build_relation(klass, attribute, value)
        relation = klass.unscoped
        comparison = relation.bind_attribute(attribute, value) do |attr, bind|
          throw FALLBACK, false if bind.unboundable?

          attr.eq(bind)
        end
        relation.where!(comparison)
      end

      def scope_relation(record, relation)
        super.extend(UnleasedExistenceQuery).tap { |scoped| scoped.direct_db = record.standalone_pair_read_db }
      end
    end
  else
    class UnleasedValidator; end
  end

  module UnleasedExistenceQuery
    attr_writer :direct_db

    def exists?(conditions = :none)
      throw FALLBACK, false unless conditions == :none

      NativeFollowPairValidation.exists_without_lease(self, @direct_db)
    end
  end

  module ExistenceQuery
    def exists?(conditions = :none)
      return super unless conditions == :none

      result = NativeFollowPairValidation.exists_on_lease(self)
      result.nil? ? super : result
    end
  end
  private_constant :AR_VERSION, :EXISTS_SQL, :EXISTS_NAME, :ExistenceQuery, :UnleasedValidator, :UnleasedExistenceQuery, :FALLBACK, :DirectProof

  # Prove the adapter-free compiler against the actual configured Rails one.
  # The sample binds never reach PostgreSQL. Only session metadata is read.
  def self.prepare_unleased(connection)
    @direct_proof = nil
    return unless stock_compiler? && connection.instance_of?(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter)
    return unless connection.open_transactions.zero? && connection.prepared_statements && !connection.preventing_writes?
    return unless plain_model? && Follow.primary_key == 'id'

    pool = Follow.connection_pool
    return unless connection.pool.equal?(pool) && default_session_config?(pool.db_config.configuration_hash)
    return unless %w(account_id target_account_id).all? { |column| Follow.column_for_attribute(column).sql_type == 'bigint' }

    sample = Follow.unscoped
    comparison = sample.bind_attribute(:account_id, 1) { |attr, bind| connection.default_uniqueness_comparison(attr, bind) }
    query = sample.where!(comparison).where(target_account_id: 2).send(:construct_relation_for_exists, :none)
    stock_key = connection.send(:to_sql_and_binds, query.arel).first(2)
    return unless stock_key.first == EXISTS_SQL && stock_key == compile_key(query)

    session = connection.select_one(<<~SQL, 'SCHEMA')&.symbolize_keys
      SELECT current_database()::text AS database_name, current_user::text AS role_name,
             current_setting('search_path') AS search_path, current_setting('row_security') AS row_security,
             c.oid::bigint AS relation_oid
      FROM pg_catalog.pg_class c
      WHERE pg_my_temp_schema() = 0 AND c.oid = to_regclass('follows')
        AND NOT pg_is_in_recovery() AND current_setting('transaction_read_only') = 'off'
        AND current_setting('transaction_isolation') = 'read committed'
        AND c.relkind = 'r' AND NOT c.relrowsecurity AND NOT c.relforcerowsecurity
    SQL
    return unless session&.fetch(:relation_oid)

    @direct_proof = DirectProof.new(Follow, pool, Follow.attribute_types, session.freeze, connection.send(:get_oid_type, 23, -1, 'one'))
  end

  def self.can_validate_before_write?(db)
    unleased_ready? && idle_direct_session?(db)
  end

  def self.unleased_ready?
    proof = @direct_proof
    return false unless proof && proof.model.equal?(Follow) && stock_compiler? && plain_model?
    return false unless HomeTimelineDatabase.follow_creation_writer_available?
    return false unless proof.pool.equal?(Follow.connection_pool) && !proof.pool.active_connection?
    return false if ActiveSupport::IsolatedExecutionState[:active_record_prepared_statements_disabled_cache].present?

    # A reset or model change keeps normal Rails discovery and validation.
    Follow.schema_cache.cached?(Follow.table_name) && Follow.attribute_types.equal?(proof.attribute_types)
  end

  def self.idle_direct_session?(db)
    pg = db.pg
    !pg.finished? && pg.status == PG::CONNECTION_OK && pg.transaction_status == PG::PQTRANS_IDLE && pg.pipeline_status == PG::PQ_PIPELINE_OFF
  end
  private_class_method :idle_direct_session?

  def self.validate_without_lease(record, attribute, value, options)
    db = record.standalone_pair_read_db
    return false unless db && record.instance_of?(Follow) && record.new_record? && attribute == :account_id && options == { scope: :target_account_id }
    return false unless value.is_a?(Integer) && record.target_account_id.is_a?(Integer) && can_validate_before_write?(db)

    validator = (@unleased_validator ||= UnleasedValidator.new(class: Follow, attributes: [:account_id], scope: :target_account_id))
    catch(FALLBACK) do
      validator.validate_each(record, attribute, value)
      true
    end
  end

  def self.exists_without_lease(relation, db)
    throw FALLBACK, false if relation.null_relation? || relation.limit_value == 0 || relation.skip_query_cache_value || relation.eager_loading?

    query = relation.send(:construct_relation_for_exists, :none)
    throw FALLBACK, false if query.where_clause.contradiction?

    sql, binds = compile_key(query)
    throw FALLBACK, false unless sql == EXISTS_SQL && binds.size == 3

    account_id, target_account_id, limit = binds.map(&:value_for_database)
    throw FALLBACK, false unless account_id.is_a?(Integer) && target_account_id.is_a?(Integer) && limit == 1

    proof = @direct_proof
    missed = false
    result = proof.pool.query_cache.compute_if_absent([sql, binds]) do
      missed = true
      row = NativeFollowReadQueries::ValidateDirectPair.call(db, **proof.session, account_id:, target_account_id:)
      throw FALLBACK, false if row&.duplicate.nil?

      rows = row.duplicate ? [[1]] : []
      ActiveRecord::Result.new(['one'], rows, [proof.integer_type].freeze, affected_rows: rows.size)
    end
    # A real hit belongs to Rails, including its cached SQL notification.
    throw FALLBACK, false unless missed

    result.rows.size == 1
  rescue PG::Error, Qsql::SchemaMismatch, Mastodon::Persistence::StatementInvalid => e
    error = e.is_a?(Mastodon::Persistence::StatementInvalid) ? e.cause : e
    case error
    when Qsql::SchemaMismatch, PG::UndefinedTable, PG::UndefinedColumn, PG::InsufficientPrivilege, PG::InvalidSqlStatementName, PG::DuplicatePstatement
      raise unless idle_direct_session?(db)

      throw FALLBACK, false
    else
      raise
    end
  end

  def self.compile_key(query)
    collector = Arel::Collectors::Composite.new(Arel::Collectors::SQLString.new, Arel::Collectors::Bind.new)
    collector.retryable = true
    collector.preparable = true
    Arel::Visitors::PostgreSQL.new(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter).compile(query.arel.ast, collector)
  end
  private_class_method :compile_key

  def self.stock_compiler?
    ActiveRecord.gem_version == AR_VERSION && ActiveRecord.query_transformers.empty?
  end
  private_class_method :stock_compiler?

  def self.plain_model?
    Follow.table_name == 'follows' && !Follow.current_scope && !Follow.global_current_scope && !Follow.default_scopes?
  end
  private_class_method :plain_model?

  def self.default_session_config?(config)
    # Timeouts and JIT do not change relation or snapshot visibility.
    visibility_neutral = /\A(?:-c (?:lock_timeout=\d+|statement_timeout=\d+|jit=(?:on|off))(?:\s+|\z))*\z/
    config.values_at(:schema_search_path, :schema_order, :variables, :options, :service).all?(&:blank?) &&
      ENV['PGSERVICE'].blank? && visibility_neutral.match?(ENV['PGOPTIONS'].to_s)
  end
  private_class_method :default_session_config?

  def self.validation_relation(relation)
    relation.extend(ExistenceQuery)
  end

  def self.exists_on_lease(relation)
    return unless ActiveRecord.gem_version == AR_VERSION && ActiveRecord.query_transformers.empty?
    return unless relation.model == Follow && !relation.null_relation? && relation.limit_value != 0
    return if relation.skip_query_cache_value || relation.eager_loading?

    pool = Follow.connection_pool
    connection = pool.active_connection
    return unless connection.instance_of?(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter) && connection.open_transactions.zero?
    return unless connection.prepared_statements && !connection.preventing_writes?

    # Derive the cache key from the real validator relation. A stock cache
    # hit must not enter the typed read block, even for a cached miss.
    query = relation.send(:construct_relation_for_exists, :none)
    return if query.where_clause.contradiction?

    sql, binds, preparable, allow_retry = connection.send(:to_sql_and_binds, query.arel)
    return unless sql == EXISTS_SQL && binds.size == 3

    account_id, target_account_id, limit = binds.map(&:value_for_database)
    return unless account_id.is_a?(Integer) && target_account_id.is_a?(Integer) && limit == 1

    read = lambda do
      typed_result(pool, connection, account_id:, target_account_id:, limit:) ||
        connection.send(:select, sql, EXISTS_NAME, binds, prepare: preparable, allow_retry:)
    end
    result = connection.query_cache_enabled ? connection.send(:cache_sql, sql, EXISTS_NAME, binds, &read) : read.call
    result.rows.size == 1
  rescue PG::Error => e
    raise connection.send(:translate_exception_class, e, sql, binds)
  end

  def self.typed_result(pool, connection, **binds)
    return unless connection.connected?

    # Read on the real Rails session, not inside the independent write
    # transaction. Any connection-local visibility stays the same as stock.
    pool.with_connection(prevent_permanent_checkout: true) do
      Qsql.source.with(connection_owner: Follow) do |db|
        pg = db.pg
        next if pg.finished? || pg.status != PG::CONNECTION_OK || pg.transaction_status != PG::PQTRANS_IDLE || pg.pipeline_status != PG::PQ_PIPELINE_OFF

        rows = NativeFollowReadQueries::ValidatePair.call(db, **binds)
        type = connection.send(:get_oid_type, 23, -1, 'one') # PostgreSQL int4 literal
        ActiveRecord::Result.new(['one'], rows, [type].freeze, affected_rows: rows.size)
      end
    end
  end
  private_class_method :typed_result
end
