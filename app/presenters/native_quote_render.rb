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

  class RenderPolicy < StatusPolicy
    private

    def author_blocking?
      current_account.blocked_by?(author, source: NativeQuoteBlockReads)
    end
  end
  private_constant :ASSOCIATIONS, :AR_VERSION, :REBLOG_SQL, :PIN_SQL, :RenderPolicy

  def self.for(status, target, viewer)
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
    model, query, key = ASSOCIATIONS.fetch(name).call
    return unless unloaded?(association, model, name)

    id = association.reflection.belongs_to? ? owner[association.reflection.foreign_key] : owner.id
    return unless id.is_a?(Integer)

    result = association_result(association, query, key, id)
    return unless result

    if %i(status_stat account_stat user application conversation).include?(name)
      attributes = result.first
      if attributes
        record = model.instantiate(attributes.to_h.except(*model.ignored_columns))
        association.set_inverse_instance(record)
      end
      association.target = record
    else
      # Keep the stock loader and inverse handling for nonempty payloads. In
      # particular, we don't prefetch a nested quote target or card author.
      records = model.send(:_load_from_sql, result) do |record|
        association.set_inverse_instance(record)
        association.set_strict_loading(record)
      end
      association.target = association.reflection.collection? ? records : records.first
    end
  end

  def everyone_role(account, user)
    return yield unless covers?(account) && user.method(:role).owner == User && unscoped?(UserRole)

    result = HomeStatusRenderReads.everyone_role do
      id = UserRole::EVERYONE_ROLE_ID
      sql = 'SELECT "user_roles".* FROM "user_roles" WHERE "user_roles"."id" = $1 LIMIT $2'
      typed_result(UserRole.where(id:).limit(1), NativeQuoteRenderQueries::EveryoneRole, id) do |actual, values|
        actual == sql && values == [id, 1]
      end&.first&.to_h
    end
    result || yield
  end

  def reblogged(status, viewer)
    return yield unless status_viewer?(status, viewer) && stock_status_scope?

    result = read_flag(status.reblogs, { account: viewer }, REBLOG_SQL, [status.id, viewer.id, 1]) do |db|
      NativeTimelineRelationshipQueries::RenderReblogged.call(db, viewer_id: viewer.id, status_id: status.id)
    end
    result.nil? ? yield : result
  end

  def pinned(status, viewer)
    return yield unless status_viewer?(status, viewer) && unscoped?(StatusPin)

    result = read_flag(viewer.status_pins, { status: }, PIN_SQL, [viewer.id, status.id, 1]) do |db|
      NativeTimelineRelationshipQueries::RenderPinned.call(db, viewer_id: viewer.id, status_id: status.id)
    end
    result.nil? ? yield : result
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
      sql = 'SELECT 1 AS one FROM "account_domain_blocks" WHERE "account_domain_blocks"."account_id" = $1 AND "account_domain_blocks"."domain" IS NULL LIMIT $2'
      result = read_flag(viewer.domain_blocks, { domain: }, sql, [viewer.id, 1]) do |db|
        NativeQuoteRenderQueries::DomainBlock.call(db, account_id: viewer.id)
      end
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

  def association_result(association, query, key, id)
    typed_result(association.scope, query, id) do |sql, values|
      stock_association_sql?(association, key, id, sql, values)
    end
  end

  def typed_result(scope, query, id)
    model = scope.klass
    return unless exact_reader?(model)

    return if scope.skip_query_cache_value || scope.eager_loading? || scope.lock_value

    model.with_connection(prevent_permanent_checkout: true) do |connection|
      sql, binds, preparable, allow_retry = connection.send(:to_sql_and_binds, scope.arel)
      values = binds.map(&:value_for_database)
      next unless yield(sql, values)

      name = "#{model.name} Load"
      read = lambda do
        HomeStatusRenderReads.read_quote_create(model) { |db| raw_association_result(connection, db, query, id) } ||
          connection.send(:select, sql, name, binds, prepare: preparable, allow_retry:)
      end
      connection.query_cache_enabled ? connection.send(:cache_sql, sql, name, binds, &read) : read.call
    end
  end

  def stock_association_sql?(association, key, id, sql, values)
    table = association.klass.quoted_table_name
    prefix = "SELECT #{table}.* FROM #{table} WHERE "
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

  def raw_association_result(connection, db, query, id)
    statement = query.variant.compile!(db)
    return unless statement.format == 0

    result = db.exec(statement, [id])
    fields = result.fields
    return unless fields.pop == 'qsql_text_result'

    # The qsql-safe alias must not leak into the Rails result or its cache.
    if query.equal?(NativeQuoteRenderQueries::TaggedObjects)
      object_id_index = fields.index('qsql_object_id')
      return unless object_id_index

      fields[object_id_index] = 'object_id'
    end

    # Use the same PG conversions as Rails before installing its cache value.
    result.type_map = db.pg.type_map_for_results
    types = fields.each_with_index.map { |name, i| connection.send(:get_oid_type, result.ftype(i), result.fmod(i), name) }
    ActiveRecord::Result.new(fields, result.values.map { |row| row.take(fields.size) }, types.freeze, affected_rows: result.cmd_tuples)
  ensure
    result&.clear
  end

  def exact_reader?(model)
    ActiveRecord.gem_version == AR_VERSION && ActiveRecord.query_transformers.empty? && HomeStatusRenderReads.quote_create_connection?(model)
  end

  def read_flag(relation, conditions, expected_sql, expected_binds)
    model = relation.klass
    return unless exact_reader?(model)
    return if relation.skip_query_cache_value || relation.eager_loading? || relation.limit_value == 0

    # Reuse the actual Rails key, as with the directed block predicate. Do
    # not skip a hit or place a result in a separate presenter cache.
    query = relation.send(:construct_relation_for_exists, conditions)
    model.with_connection(prevent_permanent_checkout: true) do |connection|
      sql, binds, preparable, allow_retry = connection.send(:to_sql_and_binds, query.arel)
      next unless sql == expected_sql && binds.map(&:value_for_database) == expected_binds

      read = lambda do
        sample = HomeStatusRenderReads.read_quote_create(model) { |db| [yield(db)] }
        next connection.send(:select, sql, "#{model.name} Exists?", binds, prepare: preparable, allow_retry:) unless sample

        rows = sample.first ? [[1]] : []
        type = connection.send(:get_oid_type, 23, -1, 'one')
        ActiveRecord::Result.new(['one'], rows, [type].freeze, affected_rows: rows.size)
      end
      result = connection.query_cache_enabled ? connection.send(:cache_sql, sql, "#{model.name} Exists?", binds, &read) : read.call
      !result.empty?
    end
  end

  def unloaded?(association, model, name)
    return false if association.loaded? || association.target.present? || association.reflection.strict_loading?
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

  def stock_status_scope?
    !Status.current_scope && !Status.global_current_scope && Status.scope_for_association.values == Status.unscoped.recent.kept.values
  end
end
