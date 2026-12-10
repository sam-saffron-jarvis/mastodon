# frozen_string_literal: true

class ProcessHashtagsService < BaseService
  def call(status, raw_tags = [], empty_tags_source: nil)
    @status        = status
    @account       = status.account
    @raw_tags      = status.local? ? Extractor.extract_hashtags(status.text) : raw_tags
    return if empty_tags_source && preload_empty_tags(empty_tags_source)

    @previous_tags = status.tags.to_a
    @current_tags  = []

    assign_tags!
    update_featured_tags!
  end

  private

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
    raise unless QsqlReadFallback.eligible_error?(e)

    pg = db.pg
    raise if pg.finished? || pg.status != PG::CONNECTION_OK || pg.transaction_status != PG::PQTRANS_IDLE || pg.pipeline_status != PG::PQ_PIPELINE_OFF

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
