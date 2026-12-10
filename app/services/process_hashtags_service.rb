# frozen_string_literal: true

class ProcessHashtagsService < BaseService
  QUOTE_RECONCILIATION_AR = Gem::Version.new('8.1.4.1')
  private_constant :QUOTE_RECONCILIATION_AR

  def call(status, raw_tags = [], empty_tags_source: nil, quote_reconciliation: false)
    @status        = status
    @account       = status.account
    @raw_tags      = status.local? ? Extractor.extract_hashtags(status.text) : raw_tags
    return if empty_tags_source && preload_empty_tags(empty_tags_source)

    association = stock_quote_tag_association if quote_reconciliation
    # The HABTM scope, statement compilation, and load can each borrow a
    # connection. Use one lease for that same stock read, not a second probe.
    @previous_tags = association ? Tag.with_connection { status.tags.to_a } : status.tags.to_a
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
