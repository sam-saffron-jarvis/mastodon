# frozen_string_literal: true

# Replace a parameterized Block existence execution, not Rails' query cache.
# A later stock read can still hit the exact entry this read populated.
module NativeQuoteBlockReads
  AR_VERSION = Gem::Version.new('8.1.4.1')
  EXISTS_SQL = 'SELECT 1 AS one FROM "blocks" WHERE "blocks"."account_id" = $1 AND "blocks"."target_account_id" = $2 LIMIT $3'
  EXISTS_NAME = 'Block Exists?'
  INTEGER_RESULT = [(defined?(ActiveRecord::Type::Integer) ? ActiveRecord::Type::Integer.new(limit: 4) : ActiveModel::Type::Integer.new(limit: 4))].freeze
  VISIBILITY_NEUTRAL_OPTIONS = /\A(?:-c (?:lock_timeout=\d+|statement_timeout=\d+|jit=(?:on|off))(?:\s+|\z))*\z/
  private_constant :AR_VERSION, :EXISTS_SQL, :EXISTS_NAME, :INTEGER_RESULT, :VISIBILITY_NEUTRAL_OPTIONS

  def self.blocking?(account, target)
    if direct_pair?(account, target)
      result = read_direct_pair(account.id, target.id)
      return result unless result.nil?
    end

    exists?(account.block_relationships, target)
  end

  def self.direct_pair?(account, target)
    return false unless HomeTimelineDatabase.direct_available? && ActiveRecord.default_timezone == :utc
    return false unless ordinary_block_model? && ordinary_pair?(account, target)
    return false if account.association_cached?(:block_relationships) || Block.current_scope || Block.global_current_scope || Block.default_scopes?
    return false unless account.method(:block_relationships).owner.equal?(Account.send(:generated_association_methods))

    pool = Block.connection_pool
    return false unless pool.equal?(Account.connection_pool) && pool.equal?(ActiveRecord::Base.connection_pool) && !pool.active_connection?
    return false if ActiveSupport::IsolatedExecutionState[:active_record_prepared_statements_disabled_cache].present?

    config = pool.db_config.configuration_hash
    config[:prepared_statements].to_s != 'false' && config.values_at(:schema_search_path, :schema_order, :variables, :options, :service).all?(&:blank?) &&
      ENV['PGSERVICE'].blank? && VISIBILITY_NEUTRAL_OPTIONS.match?(ENV['PGOPTIONS'].to_s) &&
      Block.schema_cache.cached?(Block.table_name) && ordinary_reflection?
  end

  def self.ordinary_reflection?
    reflection = Account.reflect_on_association(:block_relationships)
    reflection&.macro == :has_many && !reflection.through_reflection? && !reflection.has_scope? &&
      reflection.klass == Block && reflection.foreign_key == 'account_id' && reflection.active_record_primary_key == 'id' &&
      reflection.options[:as].nil? && !reflection.options[:disable_joins]
  end

  def self.ordinary_pair?(account, target)
    [account, target].all? { |record| record.instance_of?(Account) && record.persisted? && record.local? && record.id.is_a?(Integer) }
  end

  def self.ordinary_block_model?
    ActiveRecord.gem_version == AR_VERSION && ActiveRecord.query_transformers.empty? && Block.table_name == 'blocks' &&
      !DatabaseHelper.replica_enabled? && Block.current_role == :writing && !Block.current_preventing_writes && Block.current_shard == :default
  end

  def self.read_direct_pair(account_id, target_account_id)
    relation = Block.where(account_id:, target_account_id:)
    query = relation.send(:construct_relation_for_exists, :none)
    collector = Arel::Collectors::Composite.new(Arel::Collectors::SQLString.new, Arel::Collectors::Bind.new)
    collector.retryable = collector.preparable = true
    sql, binds = Arel::Visitors::PostgreSQL.new(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter).compile(query.arel.ast, collector)
    return unless sql == EXISTS_SQL && binds.map(&:value_for_database) == [account_id, target_account_id, 1]

    # Store exactly the Rails predicate's result, including a cached absence.
    # Neither a later stock read nor the next quote predicate gets a newer
    # snapshot until an intervening write clears the stock query cache.
    result = Block.connection_pool.query_cache.compute_if_absent([sql, binds]) do
      rows = HomeTimelineDatabase.with(connection_owner: Block) do |db|
        next unless idle?(db.pg)

        NativeStatusCreationQueries::QuoteBlockingPair.call(db, account_id:, target_account_id:, limit: 1)
      rescue Qsql::SchemaMismatch, PG::Error, Mastodon::Persistence::StatementInvalid => e
        raise unless QsqlReadFallback.recoverable?(e, db)
      end
      return unless rows

      ActiveRecord::Result.new(['one'], rows, INTEGER_RESULT, affected_rows: rows.size)
    end
    result.rows.size == 1
  end

  def self.exists?(relation, target)
    return relation.exists?(target_account: target) unless supported?(relation, target)

    # Use the actual association, condition and limit to form Rails' key.
    # A changed query shape (including a scope) declines this adapter.
    query = relation.send(:construct_relation_for_exists, target_account: target)
    Block.with_connection do |connection|
      next relation.exists?(target_account: target) unless connection.prepared_statements && !connection.transaction_open?

      sql, binds, preparable, allow_retry = connection.send(:to_sql_and_binds, query.arel)
      account_id = relation.proxy_association.owner.id
      target_account_id = target.id
      unless sql == EXISTS_SQL && binds.map(&:value_for_database) == [account_id, target_account_id, 1]
        next relation.exists?(target_account: target)
      end

      read = lambda do
        typed_result(connection, account_id, target_account_id) ||
          connection.send(:select, sql, EXISTS_NAME, binds, prepare: preparable, allow_retry:)
      end
      result = connection.query_cache_enabled ? connection.send(:cache_sql, sql, EXISTS_NAME, binds, &read) : read.call
      result.rows.size == 1
    end
  end

  def self.supported?(relation, target)
    return false unless ActiveRecord.gem_version == AR_VERSION && ActiveRecord.query_transformers.empty?
    return false if DatabaseHelper.replica_enabled? || Block.current_role != :writing || Block.current_preventing_writes || Block.current_shard != :default
    return false if Block.current_scope || Block.global_current_scope || Block.default_scopes? || !Block.connection_pool.equal?(Account.connection_pool)
    return false unless relation.is_a?(ActiveRecord::Associations::CollectionProxy) && relation.model == Block
    return false if relation.limit_value == 0 || relation.skip_query_cache_value || relation.eager_loading?

    association = relation.proxy_association
    association.reflection.name == :block_relationships && !association.reflection.has_scope? &&
      [association.owner, target].all? { |account| account.instance_of?(Account) && account.persisted? && account.local? && account.id.is_a?(Integer) }
  end

  def self.typed_result(connection, account_id, target_account_id)
    Block.with_connection(prevent_permanent_checkout: true) do
      Qsql.source.with(connection_owner: Block) do |db|
        next unless idle?(db.pg)

        begin
          rows = NativeStatusCreationQueries::QuoteBlockingPair.call(db, account_id:, target_account_id:, limit: 1)
          # PostgreSQL types the literal 1 as int4, even on an empty result.
          type = connection.send(:get_oid_type, 23, -1, 'one')
          ActiveRecord::Result.new(['one'], rows, [type].freeze, affected_rows: rows.size)
        rescue Qsql::SchemaMismatch, PG::Error, Mastodon::Persistence::StatementInvalid => e
          error = e.is_a?(Mastodon::Persistence::StatementInvalid) ? e.cause : e
          raise unless error.is_a?(Qsql::SchemaMismatch) || error.is_a?(PG::InvalidSqlStatementName) || error.is_a?(PG::DuplicatePstatement)
          raise unless idle?(db.pg)

          nil
        end
      end
    end
  rescue PG::Error => e
    raise connection.send(:translate_exception_class, e, EXISTS_SQL, [])
  end

  def self.idle?(pg)
    !pg.finished? && pg.status == PG::CONNECTION_OK && pg.transaction_status == PG::PQTRANS_IDLE && pg.pipeline_status == PG::PQ_PIPELINE_OFF
  end
  private_class_method :direct_pair?, :ordinary_reflection?, :ordinary_pair?, :ordinary_block_model?, :read_direct_pair, :supported?, :typed_result, :idle?
end
