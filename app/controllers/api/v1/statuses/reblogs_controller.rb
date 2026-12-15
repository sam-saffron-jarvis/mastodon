# frozen_string_literal: true

class Api::V1::Statuses::ReblogsController < Api::V1::Statuses::BaseController
  include Redisable
  include Lockable
  include Api::NativeWriteExperiment

  before_action -> { doorkeeper_authorize! :write, :'write:statuses' }
  before_action :require_user!
  before_action :set_reblog, only: [:create]
  skip_before_action :set_status

  override_rate_limit_headers :create, family: :statuses

  def create
    # The legacy diagnostic has no alternate writer and leases a connection.
    native_write(:status_reblog) { nil } unless @native_reblog_auth

    with_redis_lock("reblog:#{current_account.id}:#{@reblog.id}") do
      service = @native_reblog_reads ? ReblogService.new(native_reads: true) : ReblogService.new
      @status = service.call(current_account, @reblog, reblog_params)
    end

    # The boost and its nested original read the same bookmark after the write.
    # The typed repository does not share the stock Rails query-cache entry.
    render json: @status, serializer: REST::StatusSerializer, bookmark_flags: (@native_reblog_reads ? {} : nil)
  end

  def destroy
    owned = NativeReblogReads.find_owned(current_account, params[:status_id]) if @native_reblog_auth
    @status = owned ? owned.first : Status.find_by(account_id: current_account.id, reblog_of_id: params[:status_id])

    if @status
      authorize @status, :unreblog?
      native_write(:status_unreblog) { nil } unless @native_reblog_auth
      @reblog = @status.reblog
      raise Mastodon::Persistence::RecordNotFound unless @reblog

      count = @reblog.reblogs_count
      if @status.discard
        count = [count - 1, 0].max
        RemovalWorker.perform_async(@status.id)
      end
    else
      @reblog = Status.find(params[:status_id])
      count = @reblog.reblogs_count
      authorize @reblog, :show?
      native_write(:status_unreblog) { nil } unless @native_reblog_auth
    end

    relationships = StatusRelationshipsPresenter.new([@reblog], current_account.id, reblogs_map: { @reblog.id => false }, attributes_map: { @reblog.id => { reblogs_count: count } })
    render json: @reblog, serializer: REST::StatusSerializer, relationships: relationships
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if defined?(@native_reblog_auth)
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeApiAuth.reblog_auth_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    # Share only the token SELECT. Doorkeeper still validates the token;
    # last-use tracking and owner lookup run at their usual callbacks.
    @native_reblog_auth = !snapshot.resource_owner_id.nil?
    return @doorkeeper_token = nil if snapshot.missing?

    lookup = snapshot.lookup(stock_everyone_fallback: true)
    # App-only tokens reuse the row but retain stock owner and tracking logic.
    @native_api_auth_lookup = lookup if @native_reblog_auth
    @doorkeeper_token = lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_reblog_auth

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def set_reblog
    @reblog = NativeReblogReads.load(params[:status_id]) if @native_reblog_auth
    if @reblog
      @native_reblog_reads = true
      authorize @reblog, :show?, policy_class: NativeReblogReads::Policy
    else
      @reblog = Status.find(params[:status_id])
      authorize @reblog, :show?
    end
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  def reblog_params
    params.permit(:visibility)
  end
end
