# frozen_string_literal: true

# The clean, already committed quote still runs Status#save! a second time.
# Rails needs its transaction wrapper and a has-one poll read, not a row write.
class PostStatusService::StandaloneQuoteFinalSave
  AR_VERSION = Gem::Version.new('8.1.4.1')
  POLL_SQL = 'SELECT "polls".* FROM "polls" WHERE "polls"."status_id" = $1 LIMIT $2'
  VISIBILITY_NEUTRAL_OPTIONS = /\A(?:-c (?:lock_timeout=\d+|statement_timeout=\d+|jit=(?:on|off))(?:\s+|\z))*\z/
  CACHEABLE_ASSOCIATIONS = %i(account application conversation media_attachments mentions owned_conversation poll quote reblog thread).freeze
  private_constant :AR_VERSION, :POLL_SQL, :VISIBILITY_NEUTRAL_OPTIONS, :CACHEABLE_ASSOCIATIONS

  def self.enabled?
    ENV['QSQL_QUOTE_STANDALONE_FINAL_SAVE_EXPERIMENT'] == '1' || HomeTimelineDatabase.default_quote_creation_enabled?
  end

  # Save the stock PostgreSQL result codecs, not a connection. Do this at boot
  # so the first poll lookup does not lease Rails for schema or array types.
  def self.prepare!
    return unless enabled? && ActiveRecord.gem_version == AR_VERSION && HomeTimelineDatabase.direct_available?
    return if Rails.application.config.qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1'

    pool = Poll.connection_pool
    pool.with_connection(prevent_permanent_checkout: true) do |connection|
      Poll.primary_key
      Poll.define_attribute_methods
      columns = Poll.columns
      types = columns.map { |column| connection.send(:get_oid_type, column.oid, column.fmod, column.name) }
      @poll_codecs = [pool, columns.freeze, types.freeze, connection.raw_connection.type_map_for_results].freeze
    end
  end

  def self.try_save(status)
    return false unless enabled? && @poll_codecs

    new(status, @poll_codecs).try_save
  end

  def initialize(status, codecs)
    @status = status
    @pool, @columns, @types, @raw_map = codecs
  end

  def try_save
    return false unless supported?

    entered = false
    saved = Qsql.direct_source.with(connection_owner: Status) do |db|
      entered = true
      next false unless idle?(db) && !@pool.active_connection? && db.pg.parameter_status('DateStyle')&.start_with?('ISO,')
      next false if db.pooler&.pool_mode == 'statement'

      @db = db
      persist_with_hooks
    end
    return false unless saved

    # A clean save still runs the stock update webhook, after releasing the
    # direct lease just as other standalone update phases do.
    if saved == :committed
      @status.committed!(should_run_callbacks: @status.trigger_transactional_callbacks?)
    end
    true
  rescue Qsql::Pool::CheckoutTimeout
    raise if entered

    false
  end

  def find_poll(association)
    # Rails only reaches this leaf at its normal autosave validation (or with
    # an already-loaded target, not at all). The cache stores the raw SELECT
    # result, including a miss, not the instantiated association record.
    result = @pool.query_cache.compute_if_absent(@poll_key) { read_poll }
    Poll.send(:_load_from_sql, result.dup) do |record|
      raise Qsql::Error, 'Unexpected poll state during standalone quote final save' unless clean_poll?(record)

      association.set_inverse_instance_from_queries(record)
      association.set_strict_loading(record)
    end.first
  end

  private

  def supported?
    return false unless ActiveRecord.gem_version == AR_VERSION && ActiveRecord.query_transformers.empty? && ActiveRecord.default_timezone == :utc
    return false unless HomeTimelineDatabase.direct_available? && Qsql.direct_source.instance_of?(Qsql::Rails::DirectSource)
    return false if Rails.application.config.qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1' || Chewy.enabled? || Mastodon::Feature.fasp_enabled? || DatabaseHelper.replica_enabled?
    return false unless ordinary_pool? && ordinary_status? && ordinary_associations?
    return false unless Status._before_commit_callbacks.empty? && @status.send(:stock_quote_final_save_callbacks?)
    return false unless Poll._find_callbacks.empty? && Poll._initialize_callbacks.empty?

    @poll_key = poll_key
    !@poll_key.nil?
  end

  def ordinary_pool?
    return false unless @pool.equal?(ActiveRecord::Base.connection_pool) && @pool.equal?(ApplicationRecord.connection_pool)
    return false if @pool.active_connection? || @pool.pool_transaction_isolation_level || @pool.connection_descriptor.current_preventing_writes || ActiveRecord.default_transaction_isolation_level
    return false if ActiveRecord.disable_prepared_statements || ActiveSupport::IsolatedExecutionState[:active_record_prepared_statements_disabled_cache].present?
    return false unless @pool.db_config.name == 'primary' && @pool.db_config.adapter == 'postgresql' && !@pool.db_config.replica?
    return false unless ENV['PGSERVICE'].blank? && VISIBILITY_NEUTRAL_OPTIONS.match?(ENV['PGOPTIONS'].to_s)

    config = @pool.db_config.configuration_hash
    return false unless @pool.db_config.adapter_class.type_cast_config_to_boolean(config.fetch(:prepared_statements, true))
    return false unless config.values_at(:default_timezone, :schema_search_path, :schema_order, :variables, :options, :service).all?(&:blank?)

    [Status, Poll, Tag].all? do |model|
      model.connection_pool.equal?(@pool) && model.current_role == :writing && model.current_shard == :default && !model.current_preventing_writes &&
        !model.current_scope && !model.global_current_scope && (model == Status ? !model.default_scopes?(all_queries: true) : !model.default_scopes?)
    end
  end

  def ordinary_status?
    text = @status.text
    @status.instance_of?(Status) && @status.persisted? && !@status.has_changes_to_save? && !@status.readonly? && !@status.frozen? &&
      !@status.strict_loading? && !@status.marked_for_destruction? && !@status.discarded? && @status.singleton_methods.empty? &&
      !@status.instance_variable_get(:@_start_transaction_state) && !ActiveRecord::Suppressor.registry[Status.name] &&
      @status.id.is_a?(Integer) && @status.id == @status.id_in_database && @status[:local] == true && @status.public_visibility? &&
      !@status.reply? && @status.reply == false && !@status.reblog? && @status.sensitive == false && @status.spoiler_text == '' &&
      @status.conversation_id.present? && @status.poll_id.nil? && @status.ordered_media_attachment_ids == [] &&
      Status.partial_updates? && Status.primary_key == 'id' && !Status.locking_enabled? &&
      PostStatusService::StandalonePlainCreation.plain_reply_text?(text) && text == text.strip
  end

  def ordinary_associations?
    return false unless Status.reflect_on_all_associations.all? do |reflection|
      !@status.association_cached?(reflection.name) || CACHEABLE_ASSOCIATIONS.include?(reflection.name)
    end

    return false unless %i(account conversation media_attachments poll quote).all? { |name| @status.association_cached?(name) }
    return false unless %i(reblog thread).none? { |name| @status.association_cached?(name) && @status.association(name).target }

    author = @status.association(:account)
    conversation = @status.association(:conversation)
    media = @status.association(:media_attachments)
    quote = @status.association(:quote)
    return false unless [author, conversation, media, quote].all? { |association| association.loaded? && !association.stale_target? }
    return false unless author.target.instance_of?(Account) && author.target.id == @status.account_id && author.target.local?
    return false unless conversation.target.instance_of?(Conversation) && conversation.target.id == @status.conversation_id && media.target.empty?
    return false unless quote.target.instance_of?(Quote) && quote.target.persisted? && quote.target.accepted? && !quote.target.legacy? && quote.target.status_id == @status.id
    return false unless CACHEABLE_ASSOCIATIONS.excluding(:poll).all? do |name|
      !@status.association_cached?(name) || Array.wrap(@status.association(name).target).all? { |record| clean_record?(record) }
    end

    @poll = @status.association(:poll)
    reflection = @poll.reflection
    @poll.instance_of?(ActiveRecord::Associations::HasOneAssociation) && @poll.singleton_methods.empty? &&
      reflection.equal?(Status.reflect_on_association(:poll)) && reflection.klass == Poll && !reflection.has_scope? &&
      reflection.options == { inverse_of: :status, dependent: :destroy, autosave: true } && reflection.foreign_key == 'status_id' &&
      reflection.join_foreign_key == 'id' && !@poll.stale_target? && (@poll.target.nil? || (@poll.loaded? && clean_poll?(@poll.target))) &&
      Poll.table_name == 'polls' && Poll.send(:schema_loaded?) && Poll.columns == @columns && Poll.ignored_columns.empty? &&
      Poll.only_columns.empty? && !Poll.enumerate_columns_in_select_statements
  end

  def clean_record?(record)
    record.persisted? && !record.has_changes_to_save? && !record.marked_for_destruction?
  end

  def clean_poll?(record)
    record.instance_of?(Poll) && record.status_id == @status.id && clean_record?(record)
  end

  def poll_key
    # AssociationScope builds the one-hop has-one status_id predicate, and
    # sets LIMIT 1. Status's default scope selects the relation (not statement
    # cache) execution seen in the stock autosave. Keep Rails' typed bind key.
    query = Poll.unscoped.where(status_id: @status.id).limit(1)
    collector = Arel::Collectors::Composite.new(Arel::Collectors::SQLString.new, Arel::Collectors::Bind.new)
    collector.retryable = collector.preparable = true
    sql, binds = Arel::Visitors::PostgreSQL.new(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter).compile(query.arel.ast, collector)
    [sql, binds] if sql == POLL_SQL && binds.map(&:value_for_database) == [@status.id, 1]
  end

  def persist_with_hooks
    @status.extend(StatusSave)
    @poll.extend(PollRead)
    @status.instance_variable_set(:@standalone_quote_final_save, self)
    persist
  ensure
    @status.remove_instance_variable(:@standalone_quote_final_save) if @status.instance_variable_defined?(:@standalone_quote_final_save)
  end

  def persist
    @status.save!
    if @began
      @committing = true
      committed = @db.pg.exec('COMMIT') { |result| result.cmd_status == 'COMMIT' }
      raise Qsql::TransactionRolledBack, 'PostgreSQL rolled back the final quote save' unless committed
    end
    :committed
  rescue Exception => error
    pg_error = error.is_a?(PG::Error) ? error : error.cause
    known_rollback = error.is_a?(Qsql::TransactionRolledBack) || (pg_error.is_a?(PG::Error) && pg_error.result && idle?(@db))
    if !@committing || known_rollback
      rollback
      return :rolled_back if error.is_a?(Mastodon::Persistence::Rollback)
      # The poll read precedes any save or commit effects. If a deployed
      # schema no longer matches the boot codecs, resume the final save only.
      return false if !@committing && error.is_a?(Qsql::SchemaMismatch)
    else
      # Lost COMMIT: no callback, retry, or fabricated rollback. Do not
      # return a frontend with an unknown transaction state to the pool.
      @db.retire!
      @status.send(:clear_transaction_record_state)
    end
    raise unless error.is_a?(PG::Error)

    raise_pg_error(error)
  end

  def rollback
    if @began
      ActiveRecord::Base.clear_query_caches_for_current_thread if @pool.dirties_query_cache
      pg = @db.pg
      pg.exec('ROLLBACK').clear if !pg.finished? && pg.status == PG::CONNECTION_OK && pg.transaction_status != PG::PQTRANS_IDLE
    end
  rescue Exception
    @db.retire!
  ensure
    @status.rolledback!(force_restore_state: true, should_run_callbacks: @status.trigger_transactional_callbacks?)
  end

  def read_poll
    # Stock transactions materialize only on a cache miss. Begin at the
    # actual association read; keep the same transaction open through save!.
    raise Qsql::Error, 'Unexpected PostgreSQL state before final poll read' unless !@began && idle?(@db)

    @db.policy.check_transaction!
    @began = true
    @db.pg.exec('BEGIN').clear
    pg_result = @db.pg.exec_params(POLL_SQL, [@status.id, 1], 0)
    names = @columns.map(&:name)
    unless pg_result.fields == names && pg_result.ntuples <= 1 && @columns.each_with_index.all? { |column, i| pg_result.ftype(i) == column.oid && pg_result.fmod(i) == column.fmod }
      raise Qsql::SchemaMismatch, 'Unexpected PostgreSQL poll projection during standalone quote final save'
    end

    pg_result.type_map = @raw_map
    ActiveRecord::Result.new(names, pg_result.values, @types, affected_rows: pg_result.cmd_tuples)
  rescue PG::Error => error
    @db.retire! if @db.fatal_connection_error?(error)
    raise_pg_error(error)
  ensure
    pg_result&.clear
  end

  def raise_pg_error(error)
    translated = @db.translate_pg_error(error)
    raise error if translated.equal?(error)

    raise translated, cause: error
  end

  def idle?(db)
    pg = db.pg
    !pg.finished? && pg.status == PG::CONNECTION_OK && pg.transaction_status == PG::PQTRANS_IDLE && !db.pipeline?
  end

  module StatusSave
    private

    def with_transaction_returning_status
      return super unless @standalone_quote_final_save

      remember_transaction_record_state
      @_last_transaction_return_status = yield
    end

    def current_time_from_proper_timezone
      @standalone_quote_final_save ? Time.now.utc : super
    end

    def _update_row(...)
      return super unless @standalone_quote_final_save

      raise Qsql::Error, 'Unexpected status write during standalone quote final save'
    end
  end

  module PollRead
    private

    def find_target(async: false)
      phase = owner.instance_variable_get(:@standalone_quote_final_save)
      return super unless phase

      phase.find_poll(self)
    end
  end
  private_constant :StatusSave, :PollRead
end
