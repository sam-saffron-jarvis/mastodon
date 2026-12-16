# frozen_string_literal: true

class Api::V1::Timelines::HomeController < Api::V1::Timelines::BaseController
  include AsyncRefreshesConcern

  before_action -> { doorkeeper_authorize! :read, :'read:statuses' }
  before_action :require_user!

  HOME_FILTERS = %i(exclude_direct exclude_reblogs exclude_quotes exclude_replies).freeze
  HOME_CURSORS = %i(max_id since_id min_id).freeze
  PERMITTED_PARAMS = [:local, :limit, *HOME_FILTERS].freeze
  NATIVE_HOME_PARAMS = (%w(controller action format) + (PERMITTED_PARAMS + HOME_CURSORS).map(&:to_s)).freeze

  def show
    if request.headers['X-Qsql-Native'] == '1'
      try_native_home_timeline
      return if performed?
    end

    ar_fixed = nil
    with_read_replica do
      @statuses = load_statuses
      if request.headers['X-Ar-Fixed'] == '1'
        ar_fixed = ArFixedHomeTimeline.new(@statuses, current_account)
        ar_fixed.preload_quotes
      else
        HomeStatusPage.preload_quote_targets(@statuses)
      end
      @relationships = StatusRelationshipsPresenter.new(@statuses, current_user&.account_id, batch_flags: true)
    end

    if ar_fixed
      ar_fixed.preload_serialization
    else
      HomeStatusPage.preload_render_quote_accounts(@statuses, render_media: true)
    end

    add_async_refresh_header(account_home_feed.async_refresh, retry_seconds: 5)

    render json: @statuses,
           each_serializer: REST::StatusSerializer,
           relationships: @relationships,
           home_status_page: ar_fixed.nil?,
           home_render_media: ar_fixed.nil?,
           home_render_reads: (HomeStatusRenderReads::Page.new unless ar_fixed),
           status: account_home_feed.regenerating? ? 206 : 200
  end

  private

  def try_native_home_timeline
    ActiveSupport::Notifications.instrument('native.web_client_read', endpoint: :home) do |event|
      reason = native_home_fallback_reason || show_native_home_timeline
      event[:path] = reason ? :fallback : :native
      event[:reason] = reason || :supported
    end
  end

  def native_home_fallback_reason
    # Qsql uses the base connection rather than the selected ApplicationRecord pool.
    return :read_replica if replica_enabled?
    return :unsupported_params unless (params.keys - NATIVE_HOME_PARAMS).empty? && [nil, 'json'].include?(params[:format])
    return :unsupported_params unless (HOME_FILTERS + [:local]).all? { |key| params[key].nil? || params[key].is_a?(String) }
    return :unsupported_params unless (HOME_CURSORS + [:limit]).all? { |key| native_home_integer_param?(params[key]) }

    nil
  end

  def native_home_integer_param?(value)
    value.nil? || (value.is_a?(String) && (value.match?(/\A[+-]?\d+\z/) || value.blank?))
  end

  def show_native_home_timeline
    content_cache = NativeTimeline::ContentCache::DEFAULT if request.headers['X-Qsql-Content-Cache'] == '1'
    pipeline = request.headers['X-Qsql-Pipeline']
    loader = pipeline == 'max' ? NativeTimeline::MaxPipeHome : NativeTimeline::Home
    # Feed checks presence by Ruby truthiness, not by parsing a boolean string.
    filters = HOME_FILTERS.select { |key| params[key] }
    timeline = loader.new(current_account.id, limit_param(DEFAULT_STATUSES_LIMIT),
                          max_id: params[:max_id], since_id: params[:since_id], min_id: params[:min_id],
                          filters:, content_cache:, pipelined: pipeline != '0')
    return :unsupported_load unless with_read_replica { timeline.load }

    # Snapshot regeneration before serialization, but don't set native headers
    # until the renderer has accepted the page.
    refresh = account_home_feed.async_refresh
    status = account_home_feed.regenerating? ? 206 : 200
    json = timeline.json
    return :unsupported_render unless json

    @statuses = timeline.statuses
    add_async_refresh_header(refresh, retry_seconds: 5)
    render json: json, status: status
    nil
  end

  def load_statuses
    rows = account_home_feed.kept_rows(
      limit_param(DEFAULT_STATUSES_LIMIT),
      home_feed_params[:max_id],
      home_feed_params[:since_id],
      home_feed_params[:min_id]
    )
    return HomeStatusPage.project(rows, render_media: true) unless request.headers['X-Ar-Fixed'] == '1'

    HomeStatusPage.preload(rows.map { |row| Status.instantiate(row.to_h.stringify_keys) })
  end

  def account_home_feed
    HomeFeed.new(current_account, home_feed_params.slice(*HOME_FILTERS))
  end

  def home_feed_params
    params.permit(*HOME_CURSORS, *HOME_FILTERS)
  end

  def next_path
    api_v1_timelines_home_url next_path_params
  end

  def prev_path
    api_v1_timelines_home_url prev_path_params
  end
end
