# frozen_string_literal: true

# Attach quote-specific reads without preloading facts for later predicates.
module NativeQuoteCreationReads
  def self.attach_target(status)
    status.extend(TargetReads)
  end

  def self.load_target_account(status)
    return unless !Status.respond_to?(:plain_record?) && Status.respond_to?(:connection_pool)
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

  def self.load_target_stat(status, direct_db: nil)
    return unless !Status.respond_to?(:plain_record?) && status.persisted? && !status.marked_for_destruction?
    return unless defined?(ActiveRecord) && ActiveRecord.respond_to?(:default_timezone) && ActiveRecord.default_timezone == :utc
    return if DatabaseHelper.replica_enabled? || StatusStat.current_role != :writing || StatusStat.current_preventing_writes || StatusStat.current_shard != :default

    association = status.association(:status_stat)
    return if association.loaded? || association.target || status.strict_loading?
    return if association.klass != StatusStat || association.reflection.has_scope? || association.reflection.strict_loading?
    return if StatusStat.current_scope || StatusStat.global_current_scope || StatusStat.default_scopes?

    pool = StatusStat.connection_pool
    return unless pool.equal?(Status.connection_pool) && pool.equal?(Quote.connection_pool)

    # On the original path the Quote callback owns an idle Rails lease. The
    # standalone path owns a different connection and must not join Rails.
    connection = pool.active_connection
    return if direct_db ? connection : (!connection || connection.transaction_open?)

    return unless target_stat_query_cache_safe?(pool)

    result = direct_db ? sample_target_stat(direct_db, status.id) : read_target_stat(pool, status.id)
    return unless result

    install_association(association, result.first&.to_h&.stringify_keys)
    true
  end

  def self.target_stat_query_cache_safe?(pool)
    # A nonempty Rails cache may already hold the stock association snapshot.
    # Let Rails resolve it rather than replacing that snapshot with a new read.
    !pool.query_cache_enabled || (pool.dirties_query_cache && pool.query_cache.empty?)
  end

  def self.read_target_stat(pool, status_id)
    pool.with_connection(prevent_permanent_checkout: true) do |connection|
      Qsql.source.with(connection_owner: StatusStat) { |db| sample_target_stat(db, status_id) }
    rescue PG::Error => e
      raise connection.send(:translate_exception_class, e, NativeStatusCreationQueries::ParentStatusStat.variant.sql, [])
    end
  end

  def self.sample_target_stat(db, status_id)
    return unless idle?(db.pg)

    [NativeStatusCreationQueries::ParentStatusStat.call(db, status_id:)]
  rescue Qsql::SchemaMismatch, PG::Error, Mastodon::Persistence::StatementInvalid => e
    error = e.is_a?(Mastodon::Persistence::StatementInvalid) ? e.cause : e
    raise unless error.is_a?(Qsql::SchemaMismatch) || error.is_a?(PG::InvalidSqlStatementName) || error.is_a?(PG::DuplicatePstatement)
    raise unless idle?(db.pg)

    nil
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
  private_class_method :read_target_stat, :sample_target_stat, :idle?, :install_association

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
