# frozen_string_literal: true

# Request-local, lazy inputs to the stock create serializer. In contrast to the
# Home page presenter, do not batch payloads or flags for later REST fields:
# the post has committed and other requests/workers can already change them.
class NativeQuoteRender
  ASSOCIATIONS = {
    status_stat: -> { [StatusStat, NativeQuoteRenderQueries::StatusStat, 'status_id'] },
    account_stat: -> { [AccountStat, NativeQuoteRenderQueries::AccountStat, 'account_id'] },
    user: -> { [User, NativeQuoteRenderQueries::User, 'account_id'] },
    application: -> { [Doorkeeper::Application, NativeQuoteRenderQueries::Application, 'id'] },
    conversation: -> { [Conversation, NativeQuoteRenderQueries::Conversation, 'id'] },
    active_mentions: -> { [Mention, NativeQuoteRenderQueries::Mentions, 'status_id'] },
    media_attachments: -> { [MediaAttachment, NativeQuoteRenderQueries::Media, 'status_id'] },
    tags: -> { [Tag, NativeQuoteRenderQueries::Tags, 'status_id'] },
    tagged_objects: -> { [TaggedObject, NativeQuoteRenderQueries::TaggedObjects, 'status_id'] },
    preview_cards_status: -> { [PreviewCardsStatus, NativeQuoteRenderQueries::Card, 'status_id'] },
    quote: -> { [Quote, NativeQuoteRenderQueries::Quote, 'status_id'] },
  }.freeze
  AR_VERSION = Gem::Version.new('8.1.4.1')
  REBLOG_SQL = 'SELECT 1 AS one FROM "statuses" WHERE "statuses"."deleted_at" IS NULL AND "statuses"."reblog_of_id" = $1 AND "statuses"."account_id" = $2 LIMIT $3'
  PIN_SQL = 'SELECT 1 AS one FROM "status_pins" WHERE "status_pins"."account_id" = $1 AND "status_pins"."status_id" = $2 LIMIT $3'
  DOMAIN_SQL = 'SELECT 1 AS one FROM "account_domain_blocks" WHERE "account_domain_blocks"."account_id" = $1 AND "account_domain_blocks"."domain" IS NULL LIMIT $2'
  INTEGER_RESULT = [(defined?(ActiveRecord::Type::Integer) ? ActiveRecord::Type::Integer.new(limit: 4) : ActiveModel::Type::Integer.new(limit: 4))].freeze
  VISIBILITY_NEUTRAL_OPTIONS = /\A(?:-c (?:lock_timeout=\d+|statement_timeout=\d+|jit=(?:on|off))(?:\s+|\z))*\z/

  class RenderPolicy < StatusPolicy
    private

    def author_blocking?
      current_account.blocked_by?(author, source: NativeQuoteBlockReads)
    end
  end
  private_constant :ASSOCIATIONS, :AR_VERSION, :REBLOG_SQL, :PIN_SQL, :DOMAIN_SQL, :INTEGER_RESULT, :VISIBILITY_NEUTRAL_OPTIONS, :RenderPolicy

  def self.prepare_direct_reads
    return if Status.respond_to?(:plain_record?) && Status.plain_record?
    return unless Status.respond_to?(:connection_pool) && defined?(ActiveRecord) && ActiveRecord.respond_to?(:gem_version) && ActiveRecord.gem_version == AR_VERSION

    # Store only the stock PostgreSQL codecs, never an adapter or a result.
    pool = Status.connection_pool
    pool.with_connection(prevent_permanent_checkout: true) do |connection|
      models = ASSOCIATIONS.values.map { |entry| entry.call.first }.push(UserRole).uniq
      next unless models.all? { |model| model.connection_pool.equal?(pool) }

      types = models.index_with do |model|
        model.columns.to_h do |column|
          [column.name, [column, connection.send(:get_oid_type, column.oid, column.fmod, column.name)].freeze]
        end.freeze
      end.freeze
      @direct_read_codecs = [pool, connection.raw_connection.type_map_for_results, types].freeze
    end
  end

  def self.direct_read_codecs(model)
    return unless @direct_read_codecs

    pool, raw_map, types = @direct_read_codecs
    [raw_map, types[model]] if pool && pool.equal?(model.connection_pool) && types.key?(model)
  end

  def self.for(status, target, viewer)
    return unless status.respond_to?(:association) && target.respond_to?(:association)
    return unless ordinary_status?(status) && ordinary_status?(target) && ordinary_account?(viewer)
    return unless target.quote_interaction_policy.automatic.public?
    return unless status.account_id == viewer.id && target.account_id != viewer.id

    owner = status.association(:account)
    return unless owner.loaded? && !owner.stale_target? && owner.target.equal?(viewer)

    quote_association = status.association(:quote)
    quote = quote_association.target if quote_association.loaded? && !quote_association.stale_target?
    return unless quote.instance_of?(Quote) && quote.persisted? && quote.accepted? && !quote.legacy? && !quote.strict_loading?

    quoted_status = quote.association(:quoted_status)
    author = target.association(:account)
    return unless quoted_status.loaded? && !quoted_status.stale_target? && quoted_status.target.equal?(target)
    return unless author.loaded? && !author.stale_target? && ordinary_account?(author.target) && quote.quoted_account_id == author.target.id
    return unless HomeStatusRenderReads.quote_create_connection?(Status)

    new(status, target, viewer, author.target, quote)
  end

  def self.ordinary_status?(status)
    status.instance_of?(Status) && status.persisted? && !status.strict_loading? && !status.discarded? &&
      status.local? && status.public_visibility? && !status.reply? && !status.reblog? && !status.sensitive? &&
      status.poll_id.nil? && status.spoiler_text.blank? && PostStatusService::StandalonePlainCreation.plain_reply_text?(status.text)
  end

  def self.ordinary_account?(account)
    account.instance_of?(Account) && account.persisted? && !account.strict_loading? && account.local? && !account.unavailable? &&
      !account.locked? && !account.moved?
  end
  private_class_method :ordinary_status?, :ordinary_account?

  def initialize(status, target, viewer, author, quote)
    @statuses = [status, target]
    @accounts = [viewer, author]
    @quote = quote
  end

  def load(owner, name)
    return unless covers?(owner) && !owner.strict_loading?

    association = owner.association(name)
    return if association.loaded? || association.target.present? || association.reflection.strict_loading?

    model, query, key = ASSOCIATIONS.fetch(name).call
    return unless stock_association?(association, model, name)
    return unless stock_projection(model)

    id = association.reflection.belongs_to? ? owner[association.reflection.foreign_key] : owner.id
    return unless id.is_a?(Integer)

    result = direct_association_result(association, query, key, id)
    if result && result.rows.empty? && name == :status_stat && stock_empty_stat_build?(association)
      association.target = StatusStat.new(status_id: id) { |record| association.set_inverse_instance(record) }
      return
    end
    result ||= association_result(association, query, key, id)
    return unless result

    columns = result.column_types.reject { |column, _| model.attribute_types.key?(column) }
    records = result.indexed_rows.map do |row|
      model.instantiate(row, columns) do |record|
        association.set_inverse_instance(record)
        association.set_strict_loading(record)
      end
    end
    association.target = association.reflection.collection? ? records : records.first
  end

  def settings_read_source(account)
    HomeTimelineDatabase if covers?(account) && HomeTimelineDatabase.quote_setting_reader_available?
  end

  def everyone_role(account, user)
    return yield unless covers?(account) && user.method(:role).owner == User && unscoped?(UserRole)

    result = HomeStatusRenderReads.everyone_role do
      id = UserRole::EVERYONE_ROLE_ID
      sql = 'SELECT "user_roles".* FROM "user_roles" WHERE "user_roles"."id" = $1 LIMIT $2'
      scope = UserRole.where(id:).limit(1)
      if direct_reader?(UserRole) && (codecs = self.class.direct_read_codecs(UserRole)) && stock_projection(UserRole) == '"user_roles".*'
        actual, binds = unleased_sql(scope)
        if actual == sql && binds.map(&:value_for_database) == [id, 1]
          read = UserRole.connection_pool.query_cache.compute_if_absent([sql, binds]) do
            read_direct(UserRole) { |db| raw_association_result(nil, db, NativeQuoteRenderQueries::EveryoneRole, id, codecs:) }
          end
          next read.indexed_rows.first&.to_h if read
        end
      end
      typed_result(scope, NativeQuoteRenderQueries::EveryoneRole, id) do |actual, values|
        actual == sql && values == [id, 1]
      end&.first&.to_h
    end
    result || yield
  end

  def reblogged(status, viewer)
    return yield unless status_viewer?(status, viewer) && !Status.current_scope && !Status.global_current_scope

    read = ->(db) { NativeTimelineRelationshipQueries::RenderReblogged.call(db, viewer_id: viewer.id, status_id: status.id) }
    if direct_reflection?(status, :reblogs, Status, 'reblog_of_id') && Status.scope_for_association.values == Status.unscoped.recent.kept.values
      result = read_direct_flag(Status.where(reblog_of_id: status.id), { account_id: viewer.id }, REBLOG_SQL, [status.id, viewer.id, 1], &read)
      return result unless result.nil?
    end

    result = read_flag(status.reblogs, { account: viewer }, REBLOG_SQL, [status.id, viewer.id, 1], &read)
    result.nil? ? yield : result
  end

  def pinned(status, viewer)
    return yield unless status_viewer?(status, viewer) && unscoped?(StatusPin)

    read = ->(db) { NativeTimelineRelationshipQueries::RenderPinned.call(db, viewer_id: viewer.id, status_id: status.id) }
    if direct_reflection?(viewer, :status_pins, StatusPin, 'account_id')
      result = read_direct_flag(StatusPin.where(account_id: viewer.id), { status_id: status.id }, PIN_SQL, [viewer.id, status.id, 1], &read)
      return result unless result.nil?
    end

    result = read_flag(viewer.status_pins, { status: }, PIN_SQL, [viewer.id, status.id, 1], &read)
    result.nil? ? yield : result
  end

  def favourited?(status, viewer)
    render_predicate(status, viewer, FavouriteQueries::Exists) { yield }
  end

  def bookmarked?(status, viewer)
    render_predicate(status, viewer, BookmarkQueries::Exists) { yield }
  end

  def muting_conversation?(status, viewer)
    return yield unless status_viewer?(status, viewer) && direct_reader?(Status)

    conversation = status.conversation
    result = read_direct(Status) do |db|
      [!NativeConversationMuteQueries::Exists.call(db, account_id: viewer.id, conversation_id: conversation&.id).nil?]
    end
    result ? result.first : yield
  end

  def muting?(viewer, status)
    return yield unless status_viewer?(status, viewer) && direct_reader?(Status)

    viewer.send(:preloaded_relation, :muting, status.account_id) do
      render_predicate(status, viewer, MuteQueries::Muting, key: :target_account_id, id: status.account_id) { yield }
    end
  end

  def filtered(status, viewer)
    return yield unless status_viewer?(status, viewer) && status.proper.equal?(status)

    FilterCache.apply(FilterCache.for_account(viewer.id, home: direct_reader?(Status)), status) do |target|
      load(target, :media_attachments)
      target.searchable_text
    end
  end

  def filter(quote, viewer)
    return unless quote.equal?(@quote) && viewer.equal?(@accounts.first) && quote.association(:quoted_status).target.equal?(@statuses.last)
    return unless HomeStatusRenderReads.quote_create_connection?(Status)

    self
  end

  def blocking?(viewer, status)
    # Like the stock filter's id predicate, check the viewer's map first, then
    # use the one directed pair at this point. Do not install a new map.
    return viewer.blocking?(status.account_id) unless status.equal?(@statuses.last)

    viewer.blocking?(@accounts.last, source: NativeQuoteBlockReads)
  end

  def domain_blocking?(viewer, domain)
    return viewer.domain_blocking?(domain) unless viewer.equal?(@accounts.first) && domain.nil? && unscoped?(AccountDomainBlock)

    # Don't overwrite an account's existing relationship map or read a
    # directed fact early for a later visibility predicate.
    viewer.send(:preloaded_relation, :domain_blocking_by_domain, domain) do
      conditions = { domain: }
      binds = [viewer.id, 1]
      read = ->(db) { NativeQuoteRenderQueries::DomainBlock.call(db, account_id: viewer.id) }
      result = if direct_reflection?(viewer, :domain_blocks, AccountDomainBlock, 'account_id')
                 read_direct_flag(AccountDomainBlock.where(account_id: viewer.id), conditions, DOMAIN_SQL, binds, &read)
               end
      result = read_flag(viewer.domain_blocks, conditions, DOMAIN_SQL, binds, &read) if result.nil?
      result.nil? ? viewer.domain_blocking?(domain) : result
    end
  end

  def policy_allows_show?(viewer, status)
    RenderPolicy.new(viewer, status).show?
  end

  private

  def covers?(owner)
    @statuses.any? { |record| record.equal?(owner) } || @accounts.any? { |record| record.equal?(owner) }
  end

  def status_viewer?(status, viewer)
    viewer.equal?(@accounts.first) && @statuses.any? { |record| record.equal?(status) }
  end

  def render_predicate(status, viewer, query, key: :status_id, id: status.id)
    return yield unless status_viewer?(status, viewer) && status.proper.equal?(status) && direct_reader?(Status)

    result = read_direct(Status) { |db| [query.call(db, account_id: viewer.id, key => id)] }
    result ? result.first : yield
  end

  def direct_association_result(association, query, key, id)
    model = association.klass
    return unless direct_reader?(model) && (codecs = self.class.direct_read_codecs(model))

    name = association.reflection.name
    binds = if name == :tags
              edge = association.reflection.through_reflection.klass
              return unless edge.table_name == 'statuses_tags' && edge.send(:schema_loaded?) &&
                            association.reflection.source_reflection.foreign_key == 'tag_id' && association.reflection.through_reflection.foreign_key == 'status_id'

              sql = 'SELECT "tags".* FROM "tags" INNER JOIN "statuses_tags" ON "tags"."id" = "statuses_tags"."tag_id" WHERE "statuses_tags"."status_id" = $1'
              [ActiveRecord::Relation::QueryAttribute.new('status_id', id, edge.type_for_attribute('status_id'))]
            elsif simple_association?(association) || stock_active_mentions_scope?(association)
              reflection = association.reflection
              return unless reflection.join_primary_key == key && reflection.join_foreign_key == (reflection.belongs_to? ? reflection.foreign_key : 'id')

              scope = model.where(key => id)
              scope = scope.where(silent: false) if name == :active_mentions
              scope = scope.limit(1) unless reflection.collection?
              sql, attributes = unleased_sql(scope)
              attributes
            end
    return unless binds && stock_association_sql?(association, key, id, sql, binds.map(&:value_for_database))

    model.connection_pool.query_cache.compute_if_absent([sql, binds]) do
      result = read_direct(model) { |db| raw_association_result(nil, db, query, id, codecs:) }
      return unless result

      result
    end
  end

  def stock_empty_stat_build?(association)
    # Status#status_stat builds an unsaved default on a real miss. Set the
    # same foreign key and inverse before after_initialize without compiling
    # the has-one scope solely to build that unscoped record.
    reflection = association.reflection
    association.instance_of?(ActiveRecord::Associations::HasOneAssociation) &&
      reflection.options == { inverse_of: :status, dependent: nil } &&
      StatusStat._reflect_on_association(:status)&.options == { inverse_of: :status_stat } &&
      association.owner.method(:status_stat).owner == Status &&
      association.owner.method(:build_status_stat).owner == Status.send(:generated_association_methods)
  end

  def stock_active_mentions_scope?(association)
    reflection = association.reflection
    reflection.name == :active_mentions && reflection.klass == Mention && !reflection.through_reflection? &&
      reflection.scope && Mention.instance_exec(&reflection.scope).values == Mention.where(silent: false).values
  end

  def unleased_sql(scope)
    collector = Arel::Collectors::Composite.new(Arel::Collectors::SQLString.new, Arel::Collectors::Bind.new)
    collector.retryable = collector.preparable = true
    Arel::Visitors::PostgreSQL.new(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter).compile(scope.arel.ast, collector)
  end

  def read_direct(model)
    HomeTimelineDatabase.with(connection_owner: model) do |db|
      pg = db.pg
      next if pg.finished? || pg.status != PG::CONNECTION_OK || pg.transaction_status != PG::PQTRANS_IDLE || db.pipeline?
      next unless pg.parameter_status('DateStyle')&.start_with?('ISO,')

      yield db
    rescue Qsql::SchemaMismatch, PG::Error, Mastodon::Persistence::StatementInvalid => e
      raise unless QsqlReadFallback.recoverable?(e, db)

      nil
    end
  end

  def association_result(association, query, key, id)
    unless simple_association?(association)
      return typed_result(association.scope, query, id) do |sql, values|
        stock_association_sql?(association, key, id, sql, values)
      end
    end

    model = association.klass
    return unless exact_reader?(model)

    model.with_connection(prevent_permanent_checkout: true) do |connection|
      next unless connection.prepared_statements

      # Reuse Rails' schema-reset-aware statement cache for SQL and bind types
      # only. Never cache rows or take the stock reflection's own cache slot.
      reflection = association.reflection
      template = model.cached_find_by_statement(connection, [:native_quote_render, reflection]) do |params|
        scope = ActiveRecord::Associations::AssociationScope.create { params.bind }.scope(association)
        association.send(:target_scope).merge!(scope)
      end
      # Match StatementCache#execute on the pinned Rails version, but leave
      # execution and row hydration at this serializer's original checkpoint.
      bind_map = template.instance_variable_get(:@bind_map)
      builder = template.instance_variable_get(:@query_builder)
      binds = bind_map.bind(ActiveRecord::Associations::AssociationScope.get_bind_values(association.owner, reflection.chain))
      sql = builder.sql_for(binds, connection)
      next unless stock_association_sql?(association, key, id, sql, binds.map(&:value_for_database))

      read_association_sql(model, connection, query, id, sql, binds, prepare: true, allow_retry: builder.retryable)
    end
  end

  def simple_association?(association)
    reflection = association.reflection
    return false if association.disable_joins || reflection.has_scope? || reflection.through_reflection? || reflection.polymorphic?
    return false if reflection.type || !reflection.extensions.empty? || association.instance_variable_get(:@association_scope)

    scope_owner = association.method(:scope).owner
    scope_owner == ActiveRecord::Associations::Association || scope_owner == ActiveRecord::Associations::CollectionAssociation
  end

  def typed_result(scope, query, id)
    model = scope.klass
    return unless exact_reader?(model)

    return if scope.skip_query_cache_value || scope.eager_loading? || scope.lock_value

    model.with_connection(prevent_permanent_checkout: true) do |connection|
      sql, binds, preparable, allow_retry = connection.send(:to_sql_and_binds, scope.arel)
      values = binds.map(&:value_for_database)
      next unless yield(sql, values)

      read_association_sql(model, connection, query, id, sql, binds, prepare: preparable, allow_retry:)
    end
  end

  def read_association_sql(model, connection, query, id, sql, binds, prepare:, allow_retry:)
    name = "#{model.name} Load"
    read = lambda do
      HomeStatusRenderReads.read_quote_create(model) { |db| raw_association_result(connection, db, query, id) } ||
        connection.send(:select, sql, name, binds, prepare:, allow_retry:)
    end
    connection.query_cache_enabled ? connection.send(:cache_sql, sql, name, binds, &read) : read.call
  end

  def stock_projection(model)
    return if model.only_columns.any? || model.enumerate_columns_in_select_statements
    table = model.quoted_table_name
    return "#{table}.*" if model.ignored_columns.empty? && model != User
    return unless model == User && model.ignored_columns.sort == %w(encrypted_otp_secret encrypted_otp_secret_iv encrypted_otp_secret_salt skip_sign_in_token)

    # Rails enumerates visible columns for User, even when the default is
    # wildcard. The explicit qsql query omits the same legacy columns.
    model.column_names.map { |column| %(#{table}."#{column}") }.join(', ')
  end

  def stock_association_sql?(association, key, id, sql, values)
    table = association.klass.quoted_table_name
    projection = stock_projection(association.klass)
    return false unless projection

    prefix = "SELECT #{projection} FROM #{table} WHERE "
    if association.reflection.name == :active_mentions
      return (sql == %(#{prefix}#{table}."status_id" = $1 AND #{table}."silent" = $2) && values == [id, false]) ||
             (sql == %(#{prefix}#{table}."silent" = $1 AND #{table}."status_id" = $2) && values == [false, id])
    end

    if association.reflection.name == :tags
      tags_sql = 'SELECT "tags".* FROM "tags" INNER JOIN "statuses_tags" ON "tags"."id" = "statuses_tags"."tag_id" WHERE "statuses_tags"."status_id" = $1'
      return sql == tags_sql && values == [id]
    end

    expected = %(#{prefix}#{table}."#{key}" = $1)
    association.reflection.collection? ? sql == expected && values == [id] : sql == "#{expected} LIMIT $2" && values == [id, 1]
  end

  def raw_association_result(connection, db, query, id, codecs: nil)
    statement = query.variant.compile!(db)
    return unless statement.format == 0

    result = db.exec(statement, [id])
    fields = result.fields
    return unless fields.pop == 'qsql_text_result'
    return if query.equal?(NativeQuoteRenderQueries::User) && fields != User.column_names

    # The qsql-safe alias must not leak into the Rails result or its cache.
    if query.equal?(NativeQuoteRenderQueries::TaggedObjects)
      object_id_index = fields.index('qsql_object_id')
      return unless object_id_index

      fields[object_id_index] = 'object_id'
    end

    # Use the same PG conversions as Rails before installing its cache value.
    if codecs
      raw_map, metadata = codecs
      return unless fields == metadata.keys

      types = fields.each_with_index.map do |name, index|
        column, type = metadata.fetch(name)
        return unless result.ftype(index) == column.oid && result.fmod(index) == column.fmod

        type
      end
      result.type_map = raw_map
    else
      result.type_map = db.pg.type_map_for_results
      types = fields.each_with_index.map { |name, i| connection.send(:get_oid_type, result.ftype(i), result.fmod(i), name) }
    end
    rows = result.values
    rows.each(&:pop) # Drop the text-format marker, retaining the stock values.
    ActiveRecord::Result.new(fields, rows, types.freeze, affected_rows: result.cmd_tuples)
  ensure
    result&.clear
  end

  def exact_reader?(model)
    return false if Status.respond_to?(:plain_record?) && Status.plain_record?
    return false unless defined?(ActiveRecord) && ActiveRecord.respond_to?(:gem_version)

    ActiveRecord.gem_version == AR_VERSION && ActiveRecord.query_transformers.empty? && HomeStatusRenderReads.quote_create_connection?(model)
  end

  def direct_reflection?(owner, name, model, foreign_key)
    return false unless direct_reader?(model) && !owner.association_cached?(name)
    return false unless owner.method(name).owner.equal?(owner.class.send(:generated_association_methods))

    return false unless model == Status || unscoped?(model)

    reflection = owner.class._reflect_on_association(name)
    reflection&.klass == model && reflection.macro == :has_many && !reflection.has_scope? && !reflection.through_reflection? &&
      !reflection.type && !reflection.options[:disable_joins] && reflection.foreign_key == foreign_key && reflection.active_record_primary_key == 'id'
  end

  def direct_reader?(model)
    return false unless exact_reader?(model) && HomeTimelineDatabase.quote_render_reader_available?(model)
    return false if ActiveRecord.disable_prepared_statements || ActiveSupport::IsolatedExecutionState[:active_record_prepared_statements_disabled_cache].present?
    return false unless model.send(:schema_loaded?) && ENV['PGSERVICE'].blank? && VISIBILITY_NEUTRAL_OPTIONS.match?(ENV['PGOPTIONS'].to_s)

    config = model.connection_pool.db_config.configuration_hash
    config[:prepared_statements].to_s != 'false' && config.values_at(:schema_search_path, :schema_order, :variables, :options, :service, :default_timezone).all?(&:blank?)
  end

  def read_direct_flag(relation, conditions, expected_sql, expected_binds)
    query = relation.send(:construct_relation_for_exists, conditions)
    collector = Arel::Collectors::Composite.new(Arel::Collectors::SQLString.new, Arel::Collectors::Bind.new)
    collector.retryable = collector.preparable = true
    sql, binds = Arel::Visitors::PostgreSQL.new(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter).compile(query.arel.ast, collector)
    return unless sql == expected_sql && binds.map(&:value_for_database) == expected_binds

    model = relation.klass
    result = model.connection_pool.query_cache.compute_if_absent([sql, binds]) do
      exists = HomeTimelineDatabase.with(connection_owner: model) do |db|
        yield db
      rescue Qsql::SchemaMismatch, PG::Error, Mastodon::Persistence::StatementInvalid => e
        raise unless QsqlReadFallback.recoverable?(e, db)

        nil
      end
      return if exists.nil?

      rows = exists ? [[1]] : []
      ActiveRecord::Result.new(['one'], rows, INTEGER_RESULT, affected_rows: rows.size)
    end
    !result.empty?
  end

  def read_flag(relation, conditions, expected_sql, expected_binds)
    model = relation.klass
    return unless exact_reader?(model)
    return if relation.skip_query_cache_value || relation.eager_loading? || relation.lock_value || relation.limit_value == 0

    # Reuse the actual Rails key, as with the directed block predicate. Do
    # not skip a hit or place a result in a separate presenter cache.
    query = relation.send(:construct_relation_for_exists, conditions)
    model.with_connection(prevent_permanent_checkout: true) do |connection|
      sql, binds, preparable, allow_retry = connection.send(:to_sql_and_binds, query.arel)
      next unless sql == expected_sql && binds.map(&:value_for_database) == expected_binds

      read = lambda do
        exists = HomeStatusRenderReads.read_quote_create(model) { |db| yield db }
        next connection.send(:select, sql, "#{model.name} Exists?", binds, prepare: preparable, allow_retry:) if exists.nil?

        rows = exists ? [[1]] : []
        type = connection.send(:get_oid_type, 23, -1, 'one')
        ActiveRecord::Result.new(['one'], rows, [type].freeze, affected_rows: rows.size)
      end
      result = connection.query_cache_enabled ? connection.send(:cache_sql, sql, "#{model.name} Exists?", binds, &read) : read.call
      !result.empty?
    end
  end

  def stock_association?(association, model, name)
    return false unless association.klass == model && unscoped?(model)
    return false if association.reflection.has_scope? && name != :active_mentions

    if name == :tags
      edge = association.reflection.through_reflection.klass
      return false unless unscoped?(edge) && edge.connection_pool.equal?(Tag.connection_pool)
    end

    true
  end

  def unscoped?(model)
    !model.current_scope && !model.global_current_scope && !model.default_scopes?
  end
end
