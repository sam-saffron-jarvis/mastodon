# frozen_string_literal: true

class ProcessHashtagsService < BaseService
  QUOTE_RECONCILIATION_AR = Gem::Version.new('8.1.4.1')
  QUOTE_TAG_SQL = 'SELECT "tags".* FROM "tags" INNER JOIN "statuses_tags" ON "tags"."id" = "statuses_tags"."tag_id" WHERE "statuses_tags"."status_id" = $1'
  private_constant :QUOTE_RECONCILIATION_AR, :QUOTE_TAG_SQL

  def call(status, raw_tags = [], empty_tags_source: nil, quote_reconciliation: false)
    @status        = status
    @account       = status.account
    @raw_tags      = status.local? ? Extractor.extract_hashtags(status.text) : raw_tags
    return if empty_tags_source && preload_empty_tags(empty_tags_source)

    association = stock_quote_tag_association if quote_reconciliation
    # The direct read runs at the same checkpoint. On a hit, keep its sampled
    # rows for stock reconciliation rather than loading the association again.
    @previous_tags = if association && preload_quote_tags(association)
                       association.target
                     elsif association
                       Tag.with_connection { status.tags.to_a }
                     else
                       status.tags.to_a
                     end
    @current_tags  = []
    return if association && @previous_tags.empty? && association.loaded? && association.target.empty? && !association.stale_target?

    assign_tags!
    update_featured_tags!
  end

  private

  def stock_quote_tag_association
    return unless @raw_tags.empty? && @status.instance_of?(Status) && @status.persisted? && @status.local? && @status.public_visibility?
    return if @status.strict_loading? || @status.reblog? || @status.reply? || @status.sensitive?
    return if ActiveRecord.gem_version != QUOTE_RECONCILIATION_AR || DatabaseHelper.replica_enabled? || Tag.current_role != :writing

    association = @status.association(:tags)
    reflection = association.reflection
    return if association.loaded? || association.target.present? || reflection.strict_loading? || reflection.has_scope?
    return unless reflection.klass == Tag && reflection.parent_reflection&.macro == :has_and_belongs_to_many

    edge = reflection.through_reflection.klass
    pool = Tag.connection_pool
    return unless pool.equal?(Status.connection_pool) && pool.equal?(edge.connection_pool) && !pool.active_connection&.transaction_open?
    return if [Tag, edge].any? { |model| model.current_scope || model.global_current_scope || model.default_scopes? }

    association
  end

  def preload_quote_tags(association)
    return false unless HomeTimelineDatabase.quote_tag_reader_available?
    return false unless ActiveRecord.query_transformers.empty? && !Tag.enumerate_columns_in_select_statements && Tag.ignored_columns.empty? && Tag.only_columns.empty?
    return false unless @status.method(:tags).owner.equal?(Status.send(:generated_association_methods))

    reflection = association.reflection
    edge = reflection.through_reflection.klass
    return false unless Tag.table_name == 'tags' && Tag.primary_key == 'id' && edge.table_name == 'statuses_tags'
    return false unless reflection.source_reflection.foreign_key == 'tag_id' && reflection.through_reflection.foreign_key == 'status_id'

    pool = Tag.connection_pool
    return false if pool.db_config.configuration_hash[:prepared_statements].to_s == 'false'
    return false if ActiveSupport::IsolatedExecutionState[:active_record_prepared_statements_disabled_cache].present?
    return false unless edge.schema_cache.cached?(edge.table_name)

    # Same cache entry as the stock HABTM select, including cached absence.
    bind = ActiveRecord::Relation::QueryAttribute.new('status_id', @status.id, edge.type_for_attribute('status_id'))
    result = pool.query_cache.compute_if_absent([QUOTE_TAG_SQL, [bind]]) do
      rows = HomeTimelineDatabase.with(connection_owner: Tag) do |db|
        NativeStatusCreationQueries::QuoteReconciliationTags.call(db, status_id: @status.id)
      rescue Qsql::SchemaMismatch, PG::Error, ActiveRecord::StatementInvalid => e
        raise unless QsqlReadFallback.recoverable?(e, db)
      end
      return false unless rows

      columns = Tag.column_names
      names = columns.map(&:to_sym)
      values = rows.map { |row| row.to_h.values_at(*names) }
      ActiveRecord::Result.new(columns, values, affected_rows: values.size)
    end
    association.target = Tag.send(:_load_from_sql, result) do |record|
      association.set_inverse_instance(record)
      association.set_strict_loading(record)
    end
    true
  end

  def preload_empty_tags(source)
    return false unless @raw_tags.empty? && @status.instance_of?(Status) && @status.local? && @status.persisted?

    association = @status.association(:tags)
    pool = Status.connection_pool
    return false if association.loaded? || association.target.present? || Tag.current_scope || Tag.default_scopes? || !Tag.connection_pool.equal?(pool)

    empty = if source.equal?(Qsql.source)
              pool.with_connection(prevent_permanent_checkout: true) { source.with(connection_owner: Status) { |db| unattached?(db) } }
            else
              source.with(connection_owner: Status) { |db| unattached?(db) }
            end
    return false unless empty

    association.target = []
    association.loaded?
  end

  def unattached?(db)
    !NativeStatusCreationQueries::HasAttachedTags.call(db, status_id: @status.id)
  rescue Qsql::SchemaMismatch, PG::Error, ActiveRecord::StatementInvalid => e
    raise unless QsqlReadFallback.recoverable?(e, db)

    false
  end

  def assign_tags!
    @status.tags = @current_tags = Tag.find_or_create_by_names(@raw_tags)
  end

  def update_featured_tags!
    return unless @status.distributable?

    added_tags = @current_tags - @previous_tags

    FeaturedTags.increment_for(@account, added_tags.map(&:id), @status.created_at) unless added_tags.empty?

    removed_tags = @previous_tags - @current_tags

    unless removed_tags.empty?
      FeaturedTags.for_tag_ids(@account, removed_tags.map(&:id)).each do |featured_tag|
        FeaturedTags.decrement(featured_tag, @status)
      end
    end
  end
end
