# frozen_string_literal: true

class Trends::Tags < Trends::Base
  PREFIX = 'trending_tags'

  BATCH_SIZE = 100

  self.default_options = {
    threshold: 5,
    review_threshold: 3,
    max_score_cooldown: 2.days.freeze,
    max_score_halflife: 4.hours.freeze,
    decay_threshold: 1,
  }

  class Query < Trends::Query
    private

    def perform_queries
      query = @allowed ? StatusGraphQueries::TagTrendsOrdered.variant(:allowed) : StatusGraphQueries::TagTrendsOrdered
      trends = TagTrend.read { |db| query.call(db) }
      ids = trends.map(&:tag_id).uniq
      tags = ids.empty? ? {} : Tag.where(id: ids).index_by(&:id)
      items = trends.filter_map do |trend|
        tag = tags[trend.tag_id]
        tag ? [trend, tag] : nil
      end
      preferred = preferred_languages
      if preferred.present?
        items.sort_by! { |trend, _tag| [preferred.include?(trend.language) ? 0 : 1, -trend.score.to_f, -trend.id.to_i] }
      else
        items.sort_by! { |trend, _tag| [-trend.score.to_f, -trend.id.to_i] }
      end
      items = items.drop(@offset) if @offset.present?
      items = items.first(@limit) if @limit.present?
      items.map(&:last)
    end
  end

  def register(status, at_time = Time.now.utc)
    return unless !status.reblog? && status.public_visibility? && !status.account.silenced?

    status.tags.each do |tag|
      add(tag, status.account_id, at_time) if tag.usable?
    end
  end

  def add(tag, account_id, at_time = Time.now.utc)
    tag.history.add(account_id, at_time)
    record_used_id(tag.id, at_time)
  end

  def query
    Query.new(key_prefix, klass)
  end

  def refresh(at_time = Time.now.utc)
    each_existing_trend_batch(RankedTrendQueries::ExistingTags, batch_size: BATCH_SIZE) do |tags|
      calculate_scores(tags, at_time)
    end

    recently_used_ids(at_time).each_slice(BATCH_SIZE) do |ids|
      calculate_scores(Tag.where(id: ids), at_time)
    end

    TagTrend.recalculate_ordered_rank
  end

  def request_review
    score_at_threshold = TagTrend.allowed.by_rank.ranked_below(options[:review_threshold]).first&.score || 0
    tag_trends = TagTrend.not_allowed.includes(:tag)

    tag_trends.filter_map do |trend|
      tag = trend.tag

      if trend.score > score_at_threshold && !tag.trendable? && tag.requires_review_notification?
        tag.touch(:requested_review_at)
        tag
      end
    end
  end

  protected

  def key_prefix
    PREFIX
  end

  def klass
    Tag
  end

  private

  def calculate_scores(tags, at_time)
    items = tags.map do |tag|
      expected  = tag.history.get(at_time - 1.day).accounts.to_f
      expected  = 1.0 if expected.zero?
      observed  = tag.history.get(at_time).accounts.to_f
      max_time  = tag.max_score_at
      max_score = tag.max_score
      max_score = 0 if max_time.nil? || max_time < (at_time - options[:max_score_cooldown])

      score = if expected > observed || observed < options[:threshold]
                0
              else
                ((observed - expected)**2) / expected
              end

      if score > max_score
        max_score = score
        max_time  = at_time

        # Not interested in triggering any callbacks for this
        tag.record_trend_peak!(score: max_score, at_time: max_time)
      end

      decaying_score = max_score * (0.5**((at_time.to_f - max_time.to_f) / options[:max_score_halflife].to_f))

      [decaying_score, tag]
    end

    to_insert = items.filter { |(score, _)| score >= options[:decay_threshold] }
    to_delete = items.filter { |(score, _)| score < options[:decay_threshold] }

    return if to_insert.empty? && to_delete.empty?

    TagTrend.write do |db|
      if to_insert.any?
        scores, records = to_insert.transpose
        RankedTrendQueries::UpsertTags.call(db, ids: records.map(&:id), scores: scores, allowed: records.map { |record| !!record.trendable? })
      end
      RankedTrendQueries::DeleteTags.call(db, ids: to_delete.map { |_, record| record.id }) if to_delete.any?
    end
  end
end
