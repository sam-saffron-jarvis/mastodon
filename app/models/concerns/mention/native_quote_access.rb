# frozen_string_literal: true

module Mention::NativeQuoteAccess
  extend ActiveSupport::Concern

  AR_VERSION = Gem::Version.new('8.1.4.1')
  EXISTS_SQL = 'SELECT 1 AS one FROM "mentions" WHERE "mentions"."account_id" = $1 AND "mentions"."status_id" = $2 LIMIT $3'
  EXISTS_NAME = 'Mention Exists?'
  INSERT_COLUMNS = %w(account_id created_at silent status_id updated_at).freeze

  module InsertValues; end

  module ExistenceQuery
    def exists?(conditions = :none)
      return super unless conditions == :none

      result = Mention::NativeQuoteAccess.exists_on_lease(self)
      result.nil? ? super : result
    end
  end

  private_constant :AR_VERSION, :EXISTS_SQL, :EXISTS_NAME, :INSERT_COLUMNS, :InsertValues, :ExistenceQuery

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

  def attributes_with_values(attribute_names)
    super.tap { |values| values.extend(InsertValues) if native_quote_silent_access? }
  end
end
