# frozen_string_literal: true

class Api::V1::Accounts::StatusesController < Api::V1::Accounts::BaseController
  # Stock applies exclude_direct but omits it from pagination links. Keep the
  # native request allowlist separate from AccountStatusesFilter::KEYS.
  NATIVE_QUERY_KEYS = (%w(limit max_id since_id min_id exclude_direct) + AccountStatusesFilter::KEYS.map(&:to_s)).freeze

  before_action -> { authorize_if_got_token! :read, :'read:statuses' }
  before_action :set_account

  after_action :insert_pagination_headers

  def index
    cache_if_unauthenticated!
    if @native_account_statuses
      @statuses = @native_account_statuses.statuses
      return render json: @native_account_statuses.json
    end

    render_reads = typed_render_reads?
    @statuses = @status_page_rows ? load_typed_statuses(render_media: render_reads) : load_statuses
    HomeStatusPage.preload_render_quote_accounts(@statuses)
    render json: @statuses, each_serializer: REST::StatusSerializer,
           relationships: StatusRelationshipsPresenter.new(@statuses, current_user&.account_id, batch_flags: true),
           home_status_page: true, home_render_media: render_reads,
           poll_read_source: (GroupedNotificationPollReads if render_reads),
           emoji_read_source: (HomeStatusRenderReads if render_reads),
           everyone_role_loader: -> { @account_status_everyone_role ||= NativeApiAuth.everyone_role }
  end

  private

  def typed_render_reads?
    # Do not change reads on the replica-configured or explicit experiment paths,
    # including when the opt-in renderer declines a page that still has typed rows.
    !@status_page_rows.nil? && !replica_enabled? && !native_account_statuses_requested? && request.headers['X-Qsql-Native-Auth'] != '1'
  end

  def native_account_statuses_requested?
    request.headers['X-Qsql-Native'] == '1'
  end

  def set_account
    return if native_account_statuses_requested? && load_native_account_statuses

    if native_account_statuses_fallback_reason(allow_replica: true).nil?
      page = NativeAccountStatuses.new(params[:account_id].to_i, current_account, limit: limit_param(DEFAULT_STATUSES_LIMIT), params: params)
      @status_page_rows = HomeTimelineDatabase.with { |db| page.select_rows(db) }
      raise Mastodon::Persistence::RecordNotFound unless @status_page_rows

      return
    end

    super
  end

  def load_native_account_statuses
    ActiveSupport::Notifications.instrument('native.web_client_read', endpoint: :account_statuses, path: :fallback) do |event|
      reason = native_account_statuses_fallback_reason
      if reason
        event[:reason] = reason
        next false
      end

      native = NativeAccountStatuses.new(params[:account_id].to_i, current_account, limit: limit_param(DEFAULT_STATUSES_LIMIT), params: params)
      case native.load
      when :loaded
        event[:path] = :native
        event[:reason] = :supported
        @native_account_statuses = native
      when :missing
        event[:path] = :native
        event[:reason] = :missing_account
        raise Mastodon::Persistence::RecordNotFound
      else
        event[:reason] = :unsupported_status_page
        false
      end
    end
  end

  def native_account_statuses_fallback_reason(allow_replica: false)
    return :read_replica if !allow_replica && replica_enabled?
    return :unsupported_params unless request.get? && request.request_parameters.empty?
    return :unsupported_params unless (params.keys - %w(controller action account_id) - NATIVE_QUERY_KEYS).empty?

    query_keys = ActionDispatch::QueryParser.each_pair(request.query_string).map { |key, _| key }
    return :unsupported_params unless (query_keys - NATIVE_QUERY_KEYS).empty?
    return :ambiguous_params unless query_keys.uniq.size == query_keys.size

    id = params[:account_id]
    return :invalid_account_id unless id.is_a?(String) && id.match?(/\A(?:0|[1-9]\d{0,18})\z/) && id.to_i < (2**63)
    return :invalid_pagination unless %i(limit max_id since_id min_id).all? { |key| native_integer?(params[key]) }
    return :invalid_pagination if limit_param(DEFAULT_STATUSES_LIMIT).zero?

    nil
  end

  def native_integer?(value)
    value.nil? || (value.is_a?(String) && value.match?(/\A-?\d{1,19}\z/) && value.to_i.between?(-(2**63), (2**63) - 1))
  end

  def load_typed_statuses(render_media:)
    statuses = @status_page_rows.map { |row| Status.instantiate(row.to_h.stringify_keys) }
    HomeStatusPage.preload_quote_targets(HomeStatusPage.preload(statuses, render_media:))
  end

  def load_statuses
    return [] if @account.unavailable?

    HomeStatusPage.preload_quote_targets(HomeStatusPage.preload(preloaded_account_statuses))
  end

  def preloaded_account_statuses
    AccountStatusesFilter.new(@account, current_account, params).results.to_a_paginated_by_id(
      limit_param(DEFAULT_STATUSES_LIMIT),
      params_slice(:max_id, :since_id, :min_id)
    )
  end

  def pagination_params(core_params)
    params.slice(:limit, *AccountStatusesFilter::KEYS).permit(:limit, *AccountStatusesFilter::KEYS).merge(core_params)
  end

  def next_path
    api_v1_account_statuses_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_account_statuses_url pagination_params(min_id: pagination_since_id) unless @statuses.empty?
  end

  def records_continue?
    @statuses.size == limit_param(DEFAULT_STATUSES_LIMIT)
  end

  def pagination_collection
    @statuses
  end
end
