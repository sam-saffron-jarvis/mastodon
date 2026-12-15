# frozen_string_literal: true

class Trends::Statuses < Trends::Base
  PREFIX = 'trending_statuses'

  BATCH_SIZE = 100

  self.default_options = {
    threshold: 5,
    review_threshold: 3,
    score_halflife: 1.hour.freeze,
    decay_threshold: 0.3,
  }

  class Query < Trends::Query
    private

    def perform_queries
      query = @allowed ? StatusGraphQueries::StatusTrendsOrdered.variant(:allowed) : StatusGraphQueries::StatusTrendsOrdered
      trends = StatusTrend.read { |db| query.call(db) }
      ids = trends.map(&:status_id).uniq
      statuses = if ids.empty?
                   {}
                 else
                   Status.read { |db| StatusGraphQueries::FindStatuses.call(db, ids: ids) }
                         .map { |row| Status.instantiate(row.to_h.stringify_keys) }
                         .index_by(&:id)
                 end
      excluded_accounts = @account ? @account.excluded_from_timeline_account_ids.to_set : nil
      excluded_domains = @account ? @account.excluded_from_timeline_domains.to_set : nil
      items = trends.filter_map do |trend|
        status = statuses[trend.status_id]
        next unless status
        next if excluded_accounts&.include?(status.account_id)
        if excluded_domains&.any?
          domain = status.account&.domain
          next if domain && excluded_domains.include?(domain)
        end
        [trend, status]
      end
      preferred = preferred_languages
      if preferred.present?
        items.sort_by! { |trend, _status| [preferred.include?(trend.language) ? 0 : 1, -trend.score.to_f, -trend.id.to_i] }
      else
        items.sort_by! { |trend, _status| [-trend.score.to_f, -trend.id.to_i] }
      end
      items = items.drop(@offset) if @offset.present?
      items = items.first(@limit) if @limit.present?
      items.map(&:last)
    end
  end

  def register(status, at_time = Time.now.utc, &quote_reader)
    add(status.proper, status.account_id, at_time) if eligible?(status.proper, &quote_reader)
  end

  def add(status, _account_id, at_time = Time.now.utc)
    record_used_id(status.id, at_time)
  end

  def query
    Query.new(key_prefix, klass)
  end

  def refresh(at_time = Time.now.utc)
    each_existing_trend_batch(RankedTrendQueries::ExistingStatuses, batch_size: BATCH_SIZE) do |statuses|
      calculate_scores(statuses, at_time)
    end

    recently_used_ids(at_time).each_slice(BATCH_SIZE) do |ids|
      calculate_scores(Status.where(id: ids), at_time)
    end

    StatusTrend.recalculate_ordered_rank
  end

  def request_review
    StatusTrend.locales.flat_map do |language|
      score_at_threshold = StatusTrend.where(language: language, allowed: true).by_rank.ranked_below(options[:review_threshold]).first&.score || 0
      status_trends      = StatusTrend.where(language: language, allowed: false).joins(:status).includes(status: :account)

      status_trends.filter_map do |trend|
        status = trend.status

        if trend.score > score_at_threshold && !status.trendable? && status.requires_review_notification?
          status.account.touch(:requested_review_at)
          status
        end
      end
    end
  end

  protected

  def key_prefix
    PREFIX
  end

  def klass
    Status
  end

  private

  def eligible?(status, &quote_reader)
    return false unless status.created_at.past? && opted_into_trends?(status) && !sensitive_content?(status) && !status.reply? && valid_locale?(status.language)

    quote = quote_reader ? quote_reader.call(status) : status.quote
    quote.nil? || trendable_quote?(quote)
  end

  def opted_into_trends?(status)
    status.public_visibility? &&
      status.account.discoverable? &&
      !status.account.silenced?
  end

  def sensitive_content?(status)
    status.account.sensitized? || status.spoiler_text.present? || status.sensitive?
  end

  def trendable_quote?(quote)
    quote.acceptable? &&
      quote.quoted_status.present? &&
      opted_into_trends?(quote.quoted_status) &&
      !sensitive_content?(quote.quoted_status)
  end

  def calculate_scores(statuses, at_time)
    items = statuses.map do |status|
      expected  = 1.0
      observed  = (status.reblogs_count + status.favourites_count).to_f

      score = if expected > observed || observed < options[:threshold]
                0
              else
                ((observed - expected)**2) / expected
              end

      decaying_score = if score.zero? || !eligible?(status)
                         0
                       else
                         score * (0.5**((at_time.to_f - status.created_at.to_f) / options[:score_halflife].to_f))
                       end

      [decaying_score, status]
    end

    to_insert = items.filter { |(score, _)| score >= options[:decay_threshold] }
    to_delete = items.filter { |(score, _)| score < options[:decay_threshold] }

    return if to_insert.empty? && to_delete.empty?

    StatusTrend.write do |db|
      if to_insert.any?
        scores, records = to_insert.transpose
        RankedTrendQueries::UpsertStatuses.call(db, ids: records.map(&:id), scores: scores, allowed: records.map { |record| !!record.trendable? }, languages: records.map(&:language), account_ids: records.map(&:account_id))
      end
      RankedTrendQueries::DeleteStatuses.call(db, ids: to_delete.map { |_, record| record.id }) if to_delete.any?
    end
  end
end
