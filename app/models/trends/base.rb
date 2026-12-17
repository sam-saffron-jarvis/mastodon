# frozen_string_literal: true

class Trends::Base
  include Redisable
  include LanguagesHelper

  class_attribute :default_options

  attr_reader :options

  # @param [Hash] options
  # @option options [Integer] :threshold Minimum amount of uses by unique accounts to begin calculating the score
  # @option options [Integer] :review_threshold Minimum rank (lower = better) before requesting a review
  # @option options [ActiveSupport::Duration] :max_score_cooldown For this amount of time, the peak score (if bigger than current score) is decayed-from
  # @option options [ActiveSupport::Duration] :max_score_halflife How quickly a peak score decays
  def initialize(options = {})
    @options = self.class.default_options.merge(options)
  end

  def register(_status)
    raise NotImplementedError
  end

  def add(*)
    raise NotImplementedError
  end

  def refresh(*)
    raise NotImplementedError
  end

  def request_review
    raise NotImplementedError
  end

  def public_page(limit:, offset: 0, account: nil, locale: nil)
    parts = [:allowed]
    binds = { limit:, offset: [0, offset.to_i].max }
    languages = Array(account&.chosen_languages.presence || locale).compact
    if languages.any?
      parts << :preferred_language
      binds[:languages] = languages
    end
    apply_viewer_exclusions(parts, binds, account) if account

    rows = klass.read { |db| ranking.variant(*parts).call(db, **binds) }
    rows.map { |row| klass.instantiate(row.to_h) }
  end

  def moderation_page(limit:, offset: 0)
    rows = klass.read { |db| ranking.call(db, limit:, offset: [0, offset.to_i].max) }
    rows.map { |row| klass.instantiate(row.to_h) }
  end

  protected

  def key_prefix
    raise NotImplementedError
  end

  def recently_used_ids(at_time = Time.now.utc)
    redis.smembers(used_key(at_time)).map(&:to_i)
  end

  def record_used_id(id, at_time = Time.now.utc)
    redis.sadd(used_key(at_time), id)
    redis.expire(used_key(at_time), 1.day.seconds)
  end

  private

  # Only status rankings have author and domain exclusions.
  def apply_viewer_exclusions(_parts, _binds, _account); end

  def each_existing_trend_batch(query, batch_size:)
    after_id = 0
    loop do
      rows = klass.read { |db| query.call(db, after_id: after_id, limit: batch_size) }
      break if rows.empty?

      yield rows.map { |row| klass.instantiate(row.to_h) }
      break if rows.size < batch_size

      after_id = rows.last.id
    end
  end

  def used_key(at_time)
    "#{key_prefix}:used:#{at_time.beginning_of_day.to_i}"
  end
end
