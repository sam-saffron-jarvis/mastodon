# frozen_string_literal: true

# Attach quote-specific reads without preloading facts for later predicates.
module NativeQuoteCreationReads
  def self.attach_target(status)
    status.extend(TargetReads)
  end

  def self.load_target_account(status)
    association = status.association(:account)
    return if association.loaded? || association.target || status.strict_loading?
    return if association.klass != Account || association.reflection.has_scope? || association.reflection.strict_loading?
    return if Account.current_scope || Account.global_current_scope || Account.default_scopes? || !Account.connection_pool.equal?(Status.connection_pool)

    # nil from the reader declines the replacement; a nil inside the result
    # is the stock association miss.
    result = HomeTimelineDatabase.read_status_creation(Account) do |db|
      [NativeStatusCreationQueries::QuoteTargetAccount.call(db, id: status.account_id)]
    end
    install_association(association, result.first) if result
  end

  def self.load_target_stat(status)
    return unless status.persisted? && !status.marked_for_destruction? && ActiveRecord.default_timezone == :utc
    return if DatabaseHelper.replica_enabled? || StatusStat.current_role != :writing || StatusStat.current_preventing_writes || StatusStat.current_shard != :default

    association = status.association(:status_stat)
    return if association.loaded? || association.target || status.strict_loading?
    return if association.klass != StatusStat || association.reflection.has_scope? || association.reflection.strict_loading?
    return if StatusStat.current_scope || StatusStat.global_current_scope || StatusStat.default_scopes?

    pool = StatusStat.connection_pool
    return unless pool.equal?(Status.connection_pool) && pool.equal?(Quote.connection_pool)

    # The stock Quote after-update-commit callback still owns this lease.
    # Do not start a new lease or bypass a transaction or a cached read.
    connection = pool.active_connection
    return unless connection && !connection.transaction_open?
    return if pool.query_cache_enabled && (!pool.dirties_query_cache || !pool.query_cache.empty?)

    result = read_target_stat(pool, status.id)
    install_association(association, result.first&.to_h&.stringify_keys) if result
  end

  def self.read_target_stat(pool, status_id)
    query = NativeStatusCreationQueries::ParentStatusStat
    pool.with_connection(prevent_permanent_checkout: true) do |connection|
      Qsql.source.with(connection_owner: StatusStat) do |db|
        next unless idle?(db.pg)

        begin
          [query.call(db, status_id:)]
        rescue Qsql::SchemaMismatch, PG::Error, ActiveRecord::StatementInvalid => e
          error = e.is_a?(ActiveRecord::StatementInvalid) ? e.cause : e
          raise unless error.is_a?(Qsql::SchemaMismatch) || error.is_a?(PG::InvalidSqlStatementName) || error.is_a?(PG::DuplicatePstatement)
          raise unless idle?(db.pg)

          nil
        end
      end
    rescue PG::Error => e
      raise connection.send(:translate_exception_class, e, query.variant.sql, [])
    end
  end

  def self.idle?(pg)
    !pg.finished? && pg.status == PG::CONNECTION_OK && pg.transaction_status == PG::PQTRANS_IDLE && pg.pipeline_status == PG::PQ_PIPELINE_OFF
  end

  def self.install_association(association, attributes)
    if attributes
      model = association.klass
      record = model.instantiate(attributes.except(*model.ignored_columns))
      association.set_inverse_instance(record)
      association.set_strict_loading(record)
    end
    association.target = record
  end
  private_class_method :read_target_stat, :idle?, :install_association

  module TargetReads
    def account
      NativeQuoteCreationReads.load_target_account(self)
      super
    end

    def quote_block_read_source
      NativeQuoteBlockReads
    end

    def increment_count!(key)
      # Only replace the first read of the target's stat, not the unlocked
      # read/modify/save, validations, or cache invalidation that follow it.
      NativeQuoteCreationReads.load_target_stat(self) if key == :quotes_count
      super
    end
  end
  private_constant :TargetReads
end
