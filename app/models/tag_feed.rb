# frozen_string_literal: true

class TagFeed < PublicFeed
  LIMIT_PER_MODE = 4

  # @param [Tag] tag
  # @param [Account] account
  # @param [Hash] options
  # @option [Enumerable<String>] :any
  # @option [Enumerable<String>] :all
  # @option [Enumerable<String>] :none
  # @option [Boolean] :local
  # @option [Boolean] :remote
  # @option [Boolean] :only_media
  def initialize(tag, account, options = {})
    @tag = tag
    super(account, options)
  end

  # @param [Integer] limit
  # @param [Integer] max_id
  # @param [Integer] since_id
  # @param [Integer] min_id
  # @return [Array<Status>]
  def get(limit, max_id = nil, since_id = nil, min_id = nil)
    return [] if incompatible_feed_settings?

    parts = []
    binds = { limit: limit.to_i }
    apply_topic_filters!(parts, binds)

    tag_ids = match_tag_ids
    return [] if tag_ids[:any].empty?

    binds[:any_tag_ids] = tag_ids[:any]
    unless tag_ids[:all].empty?
      parts << :all_tags
      binds[:all_tag_ids] = tag_ids[:all]
    end
    unless tag_ids[:none].empty?
      parts << :none_tags
      binds[:none_tag_ids] = tag_ids[:none]
    end

    load_feed_rows(PublicFeeds::Queries::TaggedStatuses, parts, binds, max_id, since_id, min_id)
  end

  private

  def local_feed_setting
    Setting.local_topic_feed_access
  end

  def remote_feed_setting
    Setting.remote_topic_feed_access
  end

  def apply_topic_filters!(parts, binds)
    # Hashtag discovery includes public replies and does not apply the
    # generic live-feed language or reply filters.
    parts << :local if local_only?
    parts << :remote if remote_only?
    parts << :media if media_only?
    return unless account?

    parts << :exclude_accounts
    binds[:excluded_account_ids] = account.excluded_from_timeline_account_ids
    return if local_only?

    parts << :exclude_domains
    binds[:excluded_domains] = account.excluded_from_timeline_domains
  end

  def match_tag_ids
    any_names = normalize_names([@tag.name] | Array(options[:any]))
    all_names = normalize_names(options[:all])
    none_names = normalize_names(options[:none])
    names = any_names | all_names | none_names
    ids = { any: [], all: [], none: [] }
    return ids if any_names.empty?

    Tag.read do |db|
      PublicFeeds::Queries::MatchingTagIds.call(db, names:, any_names:, all_names:, none_names:)
    end.each do |row|
      ids[:any] << row.id if row.matches_any
      ids[:all] << row.id if row.matches_all
      ids[:none] << row.id if row.matches_none
    end
    ids
  end

  def normalize_names(names)
    Array(names).take(LIMIT_PER_MODE).filter_map { |name| Tag.normalize_value_for(:name, name) }
  end
end
