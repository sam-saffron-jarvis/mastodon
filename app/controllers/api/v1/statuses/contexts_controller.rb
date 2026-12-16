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

    viewer = current_account
    ancestors = StatusThreads.ancestors(@status, viewer, limit: viewer ? CONTEXT_LIMIT : ANCESTORS_LIMIT)
    descendants = StatusThreads.descendants(@status.id, viewer, limit: viewer ? CONTEXT_LIMIT : DESCENDANTS_LIMIT,
                                                                depth: viewer ? nil : DESCENDANTS_DEPTH_LIMIT)
    if @status.is_a?(NativeStatusContext)
      @status.prepare(ancestors, descendants)
      refresh_context(@status)
      render json: @status.json(current_user)
    else
      render_model_context(ancestors, descendants)
    end
  end

  private

  def render_model_context(ancestors, descendants)
    context = Context.new(ancestors: status_records(ancestors), descendants: status_records(descendants))
    if ancestors.empty? && descendants.empty?
      refresh_context(@status)
      return render json: context, serializer: REST::ContextSerializer
    end

    graph = [@status, *context.ancestors, *context.descendants]
    HomeStatusPage.preload(graph, render_media: false)
    HomeStatusPage.preload_quote_targets(graph)
    HomeStatusPage.preload_render_quote_accounts(graph)
    refresh_context(@status)
    render json: context, serializer: REST::ContextSerializer,
           relationships: StatusRelationshipsPresenter.new(graph, current_user&.account_id, batch_flags: true),
           home_status_page: true, everyone_role_loader: -> { @context_everyone_role ||= NativeApiAuth.everyone_role }
  end

  def status_records(rows)
    rows.map { |row| Status.instantiate(row.to_h.except(:allowed, :account_domain)) }
  end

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
    id = params[:status_id]
    if canonical_context_id?
      viewer = current_account
      row = HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
        NativeStatusContextQueries::RootStatus.call(db, id: id.to_i, viewer_id: viewer&.id, viewer_domain: viewer&.domain)
      end
      return not_found unless row&.allowed

      @status = projected_context? ? NativeStatusContext.new(row) : Status.instantiate(row.to_h.except(:allowed))
    else
      @status = Status.find(id)
      authorize @status, :show?
    end
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  # Explicit native requests now share the same authorized rows and renderer
  # as ordinary requests. Keep non-standard parameters and replicas on models.
  def projected_context?
    !replica_enabled? && request.query_parameters.empty? && request.request_parameters.empty? &&
      (params.keys - %w(controller action status_id)).empty?
  end

  def canonical_context_id?
    id = params[:status_id]
    id.is_a?(String) && id.match?(/\A(?:0|[1-9]\d{0,18})\z/) && id.to_i <= (2**63) - 1
  end
end
