# frozen_string_literal: true

class PublicFeed
  # @param [Account] account
  # @param [Hash] options
  # @option [Boolean] :with_replies
  # @option [Boolean] :with_reblogs
  # @option [Boolean] :local
  # @option [Boolean] :remote
  # @option [Boolean] :only_media
  def initialize(account, options = {})
    @account = account
    @options = options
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
    apply_public_filters!(parts, binds)

    load_feed_rows(StatusGraphQueries::PublicFeedStatuses, parts, binds, limit, max_id, since_id, min_id)
  end

  protected

  def apply_public_filters!(parts, binds)
    parts << :without_replies unless with_replies?
    parts << :without_reblogs unless with_reblogs?
    if local_only?
      parts << :local
    elsif remote_only?
      parts << :remote
    end
    if account?
      parts << :exclude_accounts
      binds[:excluded_account_ids] = account.excluded_from_timeline_account_ids
      unless local_only?
        parts << :exclude_domains
        binds[:excluded_domains] = account.excluded_from_timeline_domains
      end
    end
    if media_only?
      parts << :media
    end
    if account&.chosen_languages.present?
      parts << :languages
      binds[:languages] = account.chosen_languages
    end
  end

  def load_feed_rows(query, parts, binds, limit, max_id, since_id, min_id)
    ascending = min_id.present?
    binds[:ascending] = ascending
    if min_id.present?
      parts << :min_id
      binds[:min_id] = min_id.to_i
      if max_id.present?
        parts << :max_id
        binds[:max_id] = max_id.to_i
      end
    else
      if max_id.present?
        parts << :max_id
        binds[:max_id] = max_id.to_i
      end
      if since_id.present?
        parts << :since_id
        binds[:since_id] = since_id.to_i
      end
    end
    selected = parts.empty? ? query : query.variant(*parts)
    rows = Status.read { |db| selected.call(db, **binds) }.map { |row| Status.instantiate(row.to_h.stringify_keys) }
    ascending ? rows.reverse : rows
  end

  private

  attr_reader :account, :options

  def incompatible_feed_settings?
    (local_only? && !user_has_access_to_feed?(local_feed_setting)) || (remote_only? && !user_has_access_to_feed?(remote_feed_setting))
  end

  def user_has_access_to_feed?(setting)
    case setting
    when 'public'
      true
    when 'authenticated'
      @account&.user&.functional?
    when 'disabled'
      @account&.user&.can?(:view_feeds)
    end
  end

  def with_reblogs?
    options[:with_reblogs]
  end

  def with_replies?
    options[:with_replies]
  end

  def local_feed_setting
    Setting.local_live_feed_access
  end

  def remote_feed_setting
    Setting.remote_live_feed_access
  end

  def local_only?
    (options[:local] && !options[:remote]) || !user_has_access_to_feed?(remote_feed_setting)
  end

  def remote_only?
    (options[:remote] && !options[:local]) || !user_has_access_to_feed?(local_feed_setting)
  end

  def account?
    account.present?
  end

  def media_only?
    options[:only_media]
  end

  def public_scope
    Status.public_visibility.joins(:account).merge(Account.without_suspended.without_silenced)
  end

  def local_only_scope
    Status.local
  end

  def remote_only_scope
    Status.remote
  end

  def without_replies_scope
    Status.without_replies
  end

  def without_reblogs_scope
    Status.without_reblogs
  end

  def media_only_scope
    Status.joins(:media_attachments).group(:id)
  end

  def language_scope
    Status.where(language: account.chosen_languages)
  end

  def account_filters_scope
    Status.not_excluded_by_account(account).tap do |scope|
      scope.merge!(Status.not_domain_blocked_by_account(account)) unless local_only?
    end
  end
end
