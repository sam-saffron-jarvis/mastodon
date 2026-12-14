# frozen_string_literal: true

# Run just Quote.create's first transaction on the scoped sidecar. Keep the
# original records, validations, autosave ordering and transactional callbacks;
# the plain writer's insert-and-hydrate path cannot do that for a quote.
class PostStatusService::StandalonePendingQuote
  Queries = NativeStatusCreationQueries
  AR_VERSION = Gem::Version.new('8.1.4.1')
  EVENTS = %i(initialize validation validate save create update commit rollback).freeze
  MODEL_CALLBACK_FILES = %w(
    app/models/status.rb app/models/quote.rb app/models/conversation.rb
    app/models/concerns/rate_limitable.rb app/models/concerns/status/fasp_concern.rb
    app/models/concerns/status/visibility.rb app/models/concerns/status/interaction_policy_concern.rb
    app/validators/status_length_validator.rb app/validators/disallowed_hashtags_validator.rb
  ).freeze
  ROOT_COLUMNS = %w(created_at parent_account_id parent_status_id updated_at uri).freeze
  private_constant :Queries, :AR_VERSION, :EVENTS, :MODEL_CALLBACK_FILES, :ROOT_COLUMNS

  def self.try_create(status, target)
    return unless ENV['QSQL_QUOTE_STANDALONE_PENDING_EXPERIMENT'] == '1' || HomeTimelineDatabase.default_quote_creation_enabled?

    new(status, target).try_create
  end

  def initialize(status, target)
    @status = status
    @target = target
    @pool = Status.connection_pool
    @records = []
    @enrolled = []
  end

  def try_create
    return unless supported?

    grants = Rails.application.config.x.qsql_direct_write_grants.fetch(:quote_pending_creation)
    Qsql.direct_source.with(connection_owner: Quote, allowed_writes: grants) do |db|
      next unless idle?(db) && !@pool.active_connection?

      create(db)
    end
  end

  # AR calls this for Quote#save, the new status and conversation autosaves,
  # and the conversation's link update. Keep the first enrollment order.
  def enroll(record)
    @enrolled << record unless @enrolled.any? { |other| other.equal?(record) }
    record.send(:remember_transaction_record_state)
  end

  def attach(record, hooks = RecordWrites)
    @records << record
    record.extend(hooks)
    record.instance_variable_set(:@standalone_pending_quote, self)
  end

  def insert(record, values)
    case record
    when Status
      check_shape!(Status.send(:plain_insert_values?, values))
      fixed = %w(account_id application_id conversation_id language quote_approval_policy sensitive spoiler_text text visibility)
      write(Queries::InsertPlainStatus, **binds(values, fixed), **times(values))
    when Conversation
      check_shape!(values.keys.sort == ROOT_COLUMNS && %w(parent_account_id parent_status_id uri).all? { |name| values.fetch(name).value.nil? })
      write(Queries::InsertRootConversation, **times(values))
    when Quote
      insert = Quote.send(:pending_quote_insert_binds, values, allow_missing_status: @status.new_record?)
      check_shape!(insert)
      write(Queries::InsertPendingQuote, **insert)
    end
  end

  def link_conversation(record, values, constraints)
    fields = %w(parent_account_id parent_status_id)
    keys = values.keys.sort
    check_shape!(record.instance_of?(Conversation) && constraints == { 'id' => @status.conversation_id } && (keys == fields || keys == fields + ['updated_at']))
    parent = binds(values, fields)
    check_shape!(parent == { parent_account_id: @status.account_id, parent_status_id: @status.id })
    query = Queries::LinkRootConversation
    if keys.include?('updated_at')
      parent[:updated_at] = timestamp(values.fetch('updated_at'))
      query = query.variant(:timestamp)
    end
    write(query, id: record.id, **parent)
  end

  def increment_account_count(status)
    owner = status.account
    return false unless owner.equal?(@author) && !owner.association(:account_stat).loaded? && !@pool.active_connection?

    time = owner.send(:normalized_status_created_at, status.created_at)
    write(Queries::IncrementAccountStatusCount, account_id: owner.id, status_created_at: time.getutc.floor(6))
    true
  end

  def store_uri(status, uri)
    status[:uri] = uri
    status.clear_attribute_changes([:uri])
    write(Queries::StoreLocalUri, id: status.id, uri:) == 1
  end

  def post_commit_writer?
    @committed && !@pool.active_connection?
  end

  private

  def supported?
    return false unless HomeTimelineDatabase.direct_available? && Qsql.direct_source.instance_of?(Qsql::Rails::DirectSource) && Qsql.direct_source.writes_validated?
    return false if Rails.application.config.qsql.skip_boot || ENV['QSQL_SKIP_BOOT'] == '1'
    return false unless ActiveRecord.gem_version == AR_VERSION && ActiveRecord.query_transformers.empty? && ActiveRecord.default_timezone == :utc
    return false unless ActiveRecord.default_transaction_isolation_level.nil? && ActiveRecord.run_after_transaction_callbacks_in_order_defined
    return false if Chewy.enabled? || Mastodon::Feature.fasp_enabled? || DatabaseHelper.replica_enabled?

    pool_config = @pool.db_config
    return false unless @pool.equal?(ActiveRecord::Base.connection_pool) && pool_config.name == 'primary' && pool_config.adapter == 'postgresql' && !pool_config.replica?
    return false if @pool.active_connection? || @pool.pool_transaction_isolation_level || @pool.connection_descriptor.current_preventing_writes
    return false if pool_config.configuration_hash.values_at(:default_timezone, :schema_search_path, :schema_order, :variables, :options, :service).any?(&:present?)

    return false unless AccountStat.record_timestamps && supported_models? && supported_draft? && ordinary_target? && stock_callbacks?

    Status.native_plain_insert_schema? && Conversation.column_names.sort == (ROOT_COLUMNS + ['id']).sort && Quote.native_pending_insert_schema? && ordinary_conversation_reflection?
  end

  def ordinary_conversation_reflection?
    reflection = Status.reflect_on_association(:conversation)
    reflection&.macro == :belongs_to && reflection.klass == Conversation && !reflection.has_scope? && !reflection.polymorphic? &&
      reflection.foreign_key == 'conversation_id' && reflection.association_primary_key == 'id' && !reflection.options[:disable_joins]
  end

  def supported_models?
    models = { Status => 'statuses', Conversation => 'conversations', Quote => 'quotes', Account => 'accounts', AccountStat => 'account_stats', Tag => 'tags' }
    models.all? do |model, table|
      model.connection_pool.equal?(@pool) && model.current_role == :writing && model.current_shard == :default && !model.current_preventing_writes &&
        !model.current_scope && !model.global_current_scope && model.table_name == table && model.send(:schema_loaded?) &&
        (model == Status ? !model.default_scopes?(all_queries: true) : !model.default_scopes?)
    end && [Status, Conversation, Quote].all? do |model|
      model.primary_key == 'id' && !model.has_query_constraints? && !model.locking_enabled? && model.readonly_attributes.empty? &&
        model.record_timestamps && !model.partial_inserts? && model.partial_updates? && model.counter_cached_association_names.empty? &&
        !ActiveRecord::Suppressor.registry[model.name] && model.columns.none? { |column| column.name != 'id' && (column.auto_populated? || column.virtual?) }
    end
  end

  def supported_draft?
    return false unless @status.instance_of?(Status) && @status.new_record? && @status.id.nil? && @status.singleton_methods.empty?
    return false if @status.readonly? || @status.strict_loading? || @status.frozen? || @status.destroyed? || @status.marked_for_destruction?
    return false unless @status.public_visibility? && @status.sensitive == false && @status.spoiler_text == '' && @status.ordered_media_attachment_ids == []
    return false unless PostStatusService::StandalonePlainCreation.plain_reply_text?(@status.text)
    return false if @status.reply? || @status.reblog? || @status.conversation_id || @status.created_at || @status.updated_at || @status.override_timestamps
    return false if @status.instance_variable_get(:@plain_commit_with_qsql) || @status.native_quote_status_insert?
    return false unless (@status.changed_attribute_names_to_save - %w(account_id application_id language quote_approval_policy ordered_media_attachment_ids text rate_limit)).empty?
    return false unless Status.scope_for_association.values == Status.unscoped.recent.kept.values

    @author = loaded_target(@status, :account)
    return false unless ordinary_account?(@author, @status.account_id)
    return false if @author.association_cached?(:account_stat) && @author.association(:account_stat).loaded?

    # Only the two belongs-tos and the empty input media collection may have
    # been touched so far. In particular, no nested rows may autosave.
    child_targets = Status.reflect_on_all_associations.reject { |reflection| %i(account application media_attachments).include?(reflection.name) }
    return false if child_targets.any? { |reflection| @status.association_cached?(reflection.name) }
    return false if @status.association_cached?(:media_attachments) && @status.association(:media_attachments).target.present?

    application = loaded_target(@status, :application)
    @status.application_id.nil? ? application.nil? : application.instance_of?(Doorkeeper::Application) && application.persisted? && application.id == @status.application_id
  end

  def ordinary_target?
    @target.instance_of?(Status) && @target.persisted? && @target.id.is_a?(Integer) && !@target.has_changes_to_save? &&
      @target.local? && @target.public_visibility? && !@target.reply? && !@target.reblog? && !@target.discarded? &&
      ordinary_account?(loaded_target(@target, :account), @target.account_id)
  end

  def ordinary_account?(account, id)
    account.instance_of?(Account) && id.is_a?(Integer) && account.id == id && account.persisted? &&
      account.has_attribute?(:domain) && account.local? && !account.has_changes_to_save? && !account.marked_for_destruction?
  end

  def loaded_target(record, name)
    return unless record.association_cached?(name)

    association = record.association(name)
    association.target if association.loaded? && !association.stale_target?
  end

  def stock_callbacks?
    # Bundler can expose an installation through a symlink while Ruby records
    # the callback's source under the real (or another symlinked) path.
    root = Rails.root.realpath.to_s
    app_files = MODEL_CALLBACK_FILES.map { |path| File.join(root, path) }
    framework = %w(activerecord activemodel).map { |name| "#{File.realpath('lib', Gem.loaded_specs.fetch(name).full_gem_path)}/" }
    checked_files = Hash.new do |results, file|
      canonical = File.realpath(file, root) if file
      results[file] = canonical && (app_files.include?(canonical) || canonical.start_with?(*framework))
    rescue SystemCallError
      results[file] = false
    end
    [Status, Conversation, Quote].all? do |model|
      # Schema metadata was checked above. Resolve generated predicates such
      # as Conversation#uri? without requiring a prior request to that model.
      model.define_attribute_methods
      callbacks = model.__callbacks
      callbacks.fetch(:before_commit).empty? && EVENTS.all? do |event|
        callbacks.fetch(event).all? do |callback|
          filters = [callback.filter, *callback.instance_variable_get(:@if), *callback.instance_variable_get(:@unless)]
          filters.all? do |filter|
            next true if event == :create && filter.equal?(Mastodon::Snowflake::Callbacks)

            files = callback_files(model, filter)
            files.all? { |file| checked_files[file] }
          end
        end
      end
    end
  end

  def callback_files(model, filter)
    methods = case filter
              when Symbol then [model.instance_method(filter)]
              when Proc then [filter]
              when ActiveSupport::Callbacks::Conditionals::Value
                # ActiveModel adds this guard to stock after-create/save
                # callbacks. Check the wrapped block, not just its Rails class.
                predicate = filter.instance_variable_get(:@block)
                stock_path = ActiveModel::Callbacks.instance_method(:_define_after_model_callback).source_location&.first
                [predicate] if filter.instance_of?(ActiveSupport::Callbacks::Conditionals::Value) && predicate.is_a?(Proc) && predicate.source_location&.first == stock_path
              when ActiveModel::EachValidator then [filter.method(:validate), filter.method(:validate_each)]
              when ActiveModel::Validator then [filter.method(:validate)]
              end
    methods ? methods.map { |method| method.source_location&.first } : [nil]
  rescue NameError
    [nil]
  end

  def create(db)
    @db = db
    quote = Quote.new(quoted_status: @target, status: @status)
    attach(quote)
    attach(@status, StatusWrites)
    return quote unless persist(quote)

    @committed = true
    finish_records(:committed!)
    quote
  ensure
    @records.each { |record| record.remove_instance_variable(:@standalone_pending_quote) }
  end

  def persist(quote)
    ready_to_commit = false
    @db.transaction do
      # The stock save is non-bang. Return the actual invalid quote, including
      # validation errors, rather than selecting the Rails fallback.
      raise Mastodon::Persistence::Rollback unless quote.save

      ready_to_commit = true
    end
    true
  rescue Exception => error
    if !ready_to_commit || known_rollback?(error)
      finish_records(:rolledback!)
      return false if !ready_to_commit && error.is_a?(Mastodon::Persistence::Rollback)
    else
      # Lost COMMIT outcome: do not replay, undo the rate record, or run
      # commit effects. Leave the saved attributes as Rails does in this case.
      @enrolled.each { |record| record.send(:clear_transaction_record_state) while record.instance_variable_get(:@_start_transaction_state) }
    end
    raise
  end

  def known_rollback?(error)
    return true if error.is_a?(Qsql::TransactionRolledBack)

    pg_error = error.is_a?(PG::Error) ? error : error.cause
    pg_error.is_a?(PG::Error) && pg_error.result && idle?(@db)
  end

  def finish_records(action)
    rollback = action == :rolledback!
    records = @enrolled.dup
    until records.empty?
      record = records.shift
      finalize(record, action, rollback, record.trigger_transactional_callbacks?)
    end
  ensure
    records.each { |record| finalize(record, action, rollback, false) }
    @enrolled.clear
  end

  def finalize(record, action, rollback, callbacks)
    if rollback
      record.rolledback!(force_restore_state: true, should_run_callbacks: callbacks)
    else
      record.committed!(should_run_callbacks: callbacks)
    end
  end

  def idle?(db)
    pg = db.pg
    !pg.finished? && pg.status == PG::CONNECTION_OK && pg.transaction_status == PG::PQTRANS_IDLE && !db.pipeline?
  end

  def binds(values, columns)
    columns.to_h { |name| [name.to_sym, values.fetch(name).value_for_database] }
  end

  def times(values)
    { created_at: timestamp(values.fetch('created_at')), updated_at: timestamp(values.fetch('updated_at')) }
  end

  def timestamp(attribute)
    attribute.value_for_database.getutc.floor(6)
  end

  def check_shape!(condition)
    raise Qsql::Error, 'Unexpected standalone pending quote write shape' unless condition
  end

  def write(query, **binds)
    check_shape!(!@pool.active_connection? && @pool.equal?(Quote.connection_pool))
    ActiveRecord::Base.clear_query_caches_for_current_thread if @pool.dirties_query_cache
    query.call(@db, **binds)
  end

  module RecordWrites
    private

    def with_transaction_returning_status
      return super unless @standalone_pending_quote

      @standalone_pending_quote.enroll(self)
      @_last_transaction_return_status = yield
    end

    def current_time_from_proper_timezone
      @standalone_pending_quote ? Time.now.utc : super
    end

    # Rails 8.1.4.1's create callbacks, timestamps, RETURNING id and dirty
    # transition, with the adapter-dependent terminal INSERT replaced.
    def _create_record(&block)
      phase = @standalone_pending_quote
      return super unless phase

      _run_create_callbacks do
        now = current_time_from_proper_timezone
        all_timestamp_attributes_in_model.each { |name| _write_attribute(name, now) unless _read_attribute(name) }
        raise Qsql::Error, 'Unexpected primary key on standalone pending quote insert' unless self.id.nil?

        id = phase.insert(self, attributes_with_values(attributes_for_create(attribute_names_for_partial_inserts)))
        _write_attribute('id', type_for_attribute('id').deserialize(id))
        @new_record = false
        @previously_new_record = true
        block&.call(self)
        changes_applied
        id
      end
    end

    def _update_row(attribute_names, attempted_action = 'update')
      return super unless @standalone_pending_quote

      @standalone_pending_quote.link_conversation(self, attributes_with_values(attribute_names), _query_constraints_hash)
    end
  end

  module RootConversationScope
    def build(...)
      phase = owner.instance_variable_get(:@standalone_pending_quote)
      return super unless phase

      super { |record| phase.attach(record) }
    end

    private

    def scope_for_create
      return super unless owner.instance_variable_get(:@standalone_pending_quote)

      # An unscoped belongs-to with nil conversation_id supplies no attributes
      # after the singular builder removes the primary key.
      {}
    end
  end

  module StatusWrites
    include RecordWrites

    private

    def set_conversation
      association(:conversation).extend(RootConversationScope) if @standalone_pending_quote
      super
    end

    def increment_counter_caches
      phase = @standalone_pending_quote
      return super unless phase&.post_commit_writer? && !direct_visibility? && !reblog? && in_reply_to_id.nil?
      return super unless phase.increment_account_count(self)
    end

    def store_uri
      phase = @standalone_pending_quote
      return super unless phase&.post_commit_writer? && persisted? && !readonly? && id == id_in_database
      return unless uri.nil?

      phase.store_uri(self, ActivityPub::TagManager.instance.uri_for(self))
    end
  end
  private_constant :RecordWrites, :RootConversationScope, :StatusWrites
end
