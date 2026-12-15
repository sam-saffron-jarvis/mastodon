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

    any_tag_ids = tags_for(Array(@tag.name) | Array(options[:any]))
    return [] if any_tag_ids.blank?

    parts << :any_tags
    binds[:any_tag_ids] = any_tag_ids
    if options[:all].present?
      all_ids = tags_for(options[:all])
      if all_ids.present?
        parts << :all_tags
        binds[:all_tag_ids] = all_ids
      end
    end
    if options[:none].present?
      none_ids = tags_for(options[:none])
      if none_ids.present?
        parts << :none_tags
        binds[:none_tag_ids] = none_ids
      end
    end

    load_feed_rows(TagFeedQueries::Statuses, parts, binds, limit, max_id, since_id, min_id)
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

  def tags_for(names)
    Tag.matching_name(Array(names).take(LIMIT_PER_MODE)).pluck(:id) if names.present?
  end
end
