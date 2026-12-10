# frozen_string_literal: true

# Replace a parameterized Block existence execution, not Rails' query cache.
# A later stock read can still hit the exact entry this read populated.
module NativeQuoteBlockReads
  AR_VERSION = Gem::Version.new('8.1.4.1')
  EXISTS_SQL = 'SELECT 1 AS one FROM "blocks" WHERE "blocks"."account_id" = $1 AND "blocks"."target_account_id" = $2 LIMIT $3'
  EXISTS_NAME = 'Block Exists?'
  private_constant :AR_VERSION, :EXISTS_SQL, :EXISTS_NAME

  def self.blocking?(account, target)
    exists?(account.block_relationships, target)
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
        rescue Qsql::SchemaMismatch, PG::Error, ActiveRecord::StatementInvalid => e
          error = e.is_a?(ActiveRecord::StatementInvalid) ? e.cause : e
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
  private_class_method :supported?, :typed_result, :idle?
end
