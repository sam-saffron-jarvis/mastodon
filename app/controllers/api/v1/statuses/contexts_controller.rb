# frozen_string_literal: true

class Api::V1::Statuses::ContextsController < Api::BaseController
  include Authorization
  include AsyncRefreshesConcern

  before_action -> { authorize_if_got_token! :read, :'read:statuses' }
  before_action :set_status

  # This API was originally unlimited, pagination cannot be introduced without
  # breaking backwards-compatibility. Arbitrarily high number to cover most
  # conversations as quasi-unlimited, it would be too much work to render more
  # than this anyway
  CONTEXT_LIMIT = 4_096

  # This remains expensive and we don't want to show everything to logged-out users
  ANCESTORS_LIMIT         = 40
  DESCENDANTS_LIMIT       = 60
  DESCENDANTS_DEPTH_LIMIT = 20

  def show
    cache_if_unauthenticated!

    if @native_context
      refresh_context(@native_context)
      return render json: @native_context.json
    end

    ancestors_limit         = CONTEXT_LIMIT
    descendants_limit       = CONTEXT_LIMIT
    descendants_depth_limit = nil

    if current_account.nil?
      ancestors_limit         = ANCESTORS_LIMIT
      descendants_limit       = DESCENDANTS_LIMIT
      descendants_depth_limit = DESCENDANTS_DEPTH_LIMIT
    end

    ancestors_results   = @status.in_reply_to_id.nil? ? [] : StatusThreads.ancestors(@status, current_account, limit: ancestors_limit)
    descendants_results = StatusThreads.descendants(@status.id, current_account, limit: descendants_limit, depth: descendants_depth_limit)
    statuses = ancestors_results + descendants_results
    @context = Context.new(ancestors: ancestors_results, descendants: descendants_results)

    if statuses.empty?
      refresh_context(@status)
      return render json: @context, serializer: REST::ContextSerializer
    end

    graph = [@status, *statuses]
    render_media = default_context_render?
    HomeStatusPage.preload(graph, render_media:)
    HomeStatusPage.preload_quote_targets(graph)
    HomeStatusPage.preload_render_quote_accounts(graph, render_media:)
    refresh_context(@status)

    render json: @context, serializer: REST::ContextSerializer,
           relationships: StatusRelationshipsPresenter.new(graph, current_user&.account_id, batch_flags: true),
           home_status_page: true, home_render_media: render_media,
           emoji_read_source: (HomeStatusRenderReads if render_media), follow_read_source: (HomeStatusRenderReads if render_media),
           everyone_role_loader: -> { @context_everyone_role ||= NativeApiAuth.everyone_role }
  end

  private

  def refresh_context(status)
    refresh_key = "context:#{status.id}:refresh"
    async_refresh = AsyncRefresh.new(refresh_key)

    if async_refresh.running?
      add_async_refresh_header(async_refresh)
    elsif !current_account.nil? && status.should_fetch_replies?
      add_async_refresh_header(AsyncRefresh.create(refresh_key, count_results: true))

      WorkerBatch.new.within do |batch|
        batch.connect(refresh_key, threshold: 1.0)
        ActivityPub::FetchAllRepliesWorker.perform_async(status.id, { 'batch_id' => batch.id })
      end
    end
  end

  def set_status
    if native_context?
      viewer = current_account
      context = NativeStatusContext.new(
        params[:status_id].to_i, viewer,
        ancestors_limit: viewer ? CONTEXT_LIMIT : ANCESTORS_LIMIT,
        descendants_limit: viewer ? CONTEXT_LIMIT : DESCENDANTS_LIMIT,
        descendants_depth: viewer ? nil : DESCENDANTS_DEPTH_LIMIT
      )
      case context.load
      when :missing then return not_found
      when :loaded then return @native_context = context
      end
    end

    id = params[:status_id]
    if canonical_context_id?
      viewer = current_account
      row = HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
        NativeStatusContextQueries::RootStatus.call(db, id: id.to_i, viewer_id: viewer&.id, viewer_domain: viewer&.domain)
      end
      return not_found unless row&.allowed

      @status = Status.instantiate(row.to_h.stringify_keys.except('allowed'))
    else
      @status = Status.find(id)
      authorize @status, :show?
    end
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  def default_context_render?
    # Stock auth (including replicas) and explicit native fallbacks keep their previous render reads.
    @direct_api_auth == true && request.headers['X-Qsql-Native'] != '1' &&
      canonical_context_params? && request.request_parameters.empty?
  end

  def native_context?
    request.headers['X-Qsql-Native'] == '1' && !replica_enabled? && canonical_context_params?
  end

  def canonical_context_params?
    request.query_parameters.empty? && (params.keys - %w(controller action status_id)).empty? && canonical_context_id?
  end

  def canonical_context_id?
    id = params[:status_id]
    id.is_a?(String) && id.match?(/\A(?:0|[1-9]\d{0,18})\z/) && id.to_i <= (2**63) - 1
  end
end
