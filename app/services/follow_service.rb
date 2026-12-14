# frozen_string_literal: true

class FollowService < BaseService
  include Redisable
  include Payloadable
  include DomainControlHelper

  # Follow a remote user, notify remote user about the follow
  # @param [Account] source_account From which to follow
  # @param [Account] target_account Account to follow
  # @param [Hash] options
  # @option [Boolean] :reblogs Whether or not to show reblogs, defaults to true
  # @option [Boolean] :notify Whether to create notifications about new posts, defaults to false
  # @option [Array<String>] :languages Which languages to allow on the home feed from this account, defaults to all
  # @option [Boolean] :bypass_locked
  # @option [Boolean] :bypass_limit Allow following past the total follow number
  # @option [Boolean] :with_rate_limit
  # @option [String] :ref Client-side feature reference
  # An optional writer may handle :update or :create for an open-local follow.
  # It must decline before mutating; exceptions propagate without a stock retry.
  def call(source_account, target_account, options = {}, &write_follow)
    @source_account = source_account
    @target_account = target_account
    @options        = { bypass_locked: false, bypass_limit: false, with_rate_limit: false }.merge(options)

    raise Mastodon::Persistence::RecordNotFound if following_not_possible?
    raise Mastodon::NotPermittedError  if following_not_allowed?

    if already_following?
      return change_follow_options!(&write_follow)
    elsif @source_account.requested?(@target_account, **policy_read_options)
      return change_follow_request_options!
    end

    ActivityTracker.increment('activity:interactions')
    FeatureUsageTracker.for(:follow).increment(@options[:ref])

    # When an account follows someone for the first time, avoid showing
    # an empty home feed while the follow request is being processed
    # and the feeds are being merged
    mark_home_feed_as_partial! if @source_account.not_following_anyone?(**policy_read_options)

    if (@target_account.locked? && !@options[:bypass_locked]) || @source_account.silenced? || @target_account.activitypub?
      request_follow!
    elsif @target_account.local?
      direct_follow!(&write_follow)
    end
  end

  private

  def mark_home_feed_as_partial!
    HomeFeed.new(@source_account).regeneration_in_progress!
  end

  def following_not_possible?
    @target_account.nil? || @target_account.id == @source_account.id || @target_account.unavailable?
  end

  def following_not_allowed?
    domain_not_allowed?(@target_account.domain) ||
      @target_account.blocking?(@source_account, **policy_read_options) ||
      @source_account.blocking?(@target_account, **policy_read_options) ||
      @target_account.moved? || (!@target_account.local? && @target_account.ostatus?) ||
      @source_account.domain_blocking?(@target_account.domain, **policy_read_options)
  end

  def policy_read_options
    source = @options[:policy_source]
    return {} unless source && @options[:with_rate_limit] && !@options[:bypass_limit] && !@options[:bypass_locked] && open_local_follow?

    { source: }
  end

  def already_following?
    source = @options[:following_source]
    if source && open_local_follow?
      @source_account.following?(@target_account, source:, standalone: policy_read_options[:source].equal?(source))
    else
      @source_account.following?(@target_account)
    end
  end

  def open_local_follow?
    @source_account.local? && @target_account.local? && !@target_account.locked? && !@source_account.silenced? && !@target_account.activitypub?
  end

  def change_follow_options!
    write_options = ->(follow) { yield :update, follow } if block_given? && open_local_follow?
    @source_account.follow!(@target_account, **follow_options, &write_options)
  end

  def change_follow_request_options!
    @source_account.request_follow!(@target_account, **follow_options)
  end

  def request_follow!
    follow_request = @source_account.request_follow!(@target_account, **follow_options.merge(rate_limit: @options[:with_rate_limit], bypass_limit: @options[:bypass_limit]))

    if @target_account.local?
      LocalNotificationWorker.perform_async(@target_account.id, follow_request.id, FollowRequests::ACTIVITY_TYPE, 'follow_request')
    elsif @target_account.activitypub?
      ActivityPub::DeliveryWorker.perform_async(build_json(follow_request), @source_account.id, @target_account.inbox_url, { 'bypass_availability' => true })
    end

    follow_request
  end

  def direct_follow!
    options = follow_options.merge(rate_limit: @options[:with_rate_limit], bypass_limit: @options[:bypass_limit])
    follow = yield :create, options if block_given? && open_local_follow? && options[:rate_limit] && !options[:bypass_limit] && !@options[:bypass_locked]
    follow ||= @source_account.follow!(@target_account, **options)

    LocalNotificationWorker.perform_async(@target_account.id, follow.id, follow.class.name, 'follow')
    MergeWorker.perform_async(@target_account.id, @source_account.id, 'home')
    MergeWorker.push_bulk(affected_list_ids) do |list_id|
      [@target_account.id, list_id, 'list']
    end

    follow
  end

  def affected_list_ids
    source = policy_read_options[:source]
    return stock_list_ids unless source

    source.list_ids(@source_account, @target_account) { stock_list_ids }
  end

  def stock_list_ids
    Lists::List.owned_ids_with_member(@source_account.id, @target_account.id)
  end

  def build_json(follow_request)
    serialize_payload(follow_request, ActivityPub::FollowSerializer).to_json
  end

  def follow_options
    @options.slice(:reblogs, :notify, :languages)
  end
end
