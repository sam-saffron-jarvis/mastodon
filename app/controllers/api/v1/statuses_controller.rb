# frozen_string_literal: true

class Api::V1::StatusesController < Api::BaseController
  include Authorization
  include Api::InteractionPoliciesConcern
  include Api::NativeStatusRead
  include Api::NativeWriteExperiment

  before_action -> { authorize_if_got_token! :read, :'read:statuses' }, except: [:create, :update, :destroy]
  before_action -> { doorkeeper_authorize! :write, :'write:statuses' }, only:   [:create, :update, :destroy]
  before_action :require_user!, except:      [:index, :show]
  before_action :set_statuses, only:         [:index]
  before_action :set_thread, only:           [:create]
  before_action :set_quoted_status, only:    [:create]
  before_action :check_statuses_limit, only: [:index]

  override_rate_limit_headers :create, family: :statuses
  override_rate_limit_headers :update, family: :statuses

  def index
    @statuses = preload_collection(@statuses, Status)
    render json: @statuses, each_serializer: REST::StatusSerializer
  end

  def show
    set_status_for_show
    return if performed?

    cache_if_unauthenticated!
    return render json: @native_status_show.json(single: true) if @native_status_show

    if @typed_status_show
      return render json: @status, serializer: REST::StatusSerializer, relationships: @status_show_relationships,
                    home_render_reads: HomeStatusRenderReads, poll_read_source: GroupedNotificationPollReads, settings_read_source: HomeStatusRenderReads
    end

    @status = preload_collection([@status], Status).first
    render json: @status, serializer: REST::StatusSerializer
  end

  def create
    values = status_params
    @status = PostStatusService.new.call(
      current_user.account,
      text: values[:status],
      thread: @thread,
      quoted_status: @quoted_status,
      quote_approval_policy: quote_approval_policy,
      media_ids: values[:media_ids],
      sensitive: values[:sensitive],
      spoiler_text: values[:spoiler_text],
      visibility: values[:visibility],
      language: values[:language],
      scheduled_at: values[:scheduled_at],
      application: doorkeeper_token.application,
      poll: values[:poll],
      allowed_mentions: values[:allowed_mentions],
      idempotency: request.headers['Idempotency-Key'],
      with_rate_limit: true
    )

    render json: @status, serializer: serializer_for_status
  rescue PostStatusService::UnexpectedMentionsError => e
    render json: unexpected_accounts_error_json(e), status: 422
  end

  def update
    @status = Status.find_by(id: params[:id], account_id: current_account.id) || raise(Mastodon::Persistence::RecordNotFound)
    authorize @status, :update?
    native_write(:status_update) { nil }

    update_options = {
      text: status_params[:status],
      media_ids: status_params[:media_ids],
      media_attributes: status_params[:media_attributes],
      sensitive: status_params[:sensitive],
      language: status_params[:language],
      spoiler_text: status_params[:spoiler_text],
      poll: status_params[:poll],
    }

    update_options[:quote_approval_policy] = quote_approval_policy if status_params[:quote_approval_policy].present?

    UpdateStatusService.new.call(@status, current_account.id, update_options)

    render json: @status, serializer: REST::StatusSerializer
  end

  def destroy
    @status = Status.find_by(id: params[:id], account_id: current_account.id) || raise(Mastodon::Persistence::RecordNotFound)
    authorize @status, :destroy?
    native_write(:status_delete) { nil }

    # JSON is generated before `discard_with_reblogs` in order to have the proper URL
    # for media attachments, as it would otherwise redirect to the media proxy
    json = render_to_body json: @status, serializer: REST::StatusSerializer, source_requested: true

    @status.discard_with_reblogs
    StatusPin.for_status(@status.id)&.destroy
    @status.account.statuses_count = @status.account.statuses_count - 1

    RemovalWorker.perform_async(@status.id, { 'redraft' => !truthy_param?(:delete_media) })

    render json: json
  end

  private

  def doorkeeper_token
    return super unless action_name == 'show'
    return @doorkeeper_token if @native_status_show_id
    return super if defined?(@doorkeeper_token) || defined?(@native_status_show_id)

    @native_status_show_id = nil
    id = NativeStatusShow.request_id(request)
    return super unless id

    # Claim the same token SELECT that stock Doorkeeper would read from the
    # Rails request cache. With no valid marker, let Doorkeeper read normally.
    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_status_show_id = id
    @native_api_auth_lookup = snapshot.lookup
    @doorkeeper_token = @native_api_auth_lookup.token
    @doorkeeper_token
  end

  def track_access_token_last_use(token)
    return NativeApiAuth.track_guarded_last_use(token, request) if @native_status_show_id && token.resource_owner_id && @current_user&.account

    super
  end

  def set_statuses
    @statuses = Status.permitted_statuses_from_ids(status_ids, current_account)
  end

  def typed_status_show
    if @native_status_show_id
      return unless @doorkeeper_token&.resource_owner_id && (viewer = current_account)

      id = @native_status_show_id
    else
      id = NativeStatusShow.request_id(request, anonymous: true)
      return unless id && doorkeeper_token.nil? && current_user.nil?
    end
    return unless NativeStatusShow.connection?

    ActiveSupport::Notifications.instrument('native.status_show', path: :fallback) do |event|
      NativeStatusShow.load(id, viewer).tap { |result| event[:path] = :typed if result }
    end
  end

  def explicit_status_show
    native_status_read(:status, %w(id)) do |feed|
      status_id = native_status_read_id
      if status_id
        case feed.show(status_id)
        when :loaded then feed
        when :missing then :missing
        end
      end
    end
  end

  def set_status_for_show
    @native_status_show = explicit_status_show
    return not_found if @native_status_show == :missing
    return if @native_status_show

    typed = typed_status_show
    return not_found if typed == :missing
    if typed
      @typed_status_show = true
      @status, @status_show_relationships = typed
      return
    end

    set_status
  end

  def set_status
    @status = Status.find(params[:id])
    authorize @status, :show?
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  def set_thread
    id = status_params[:in_reply_to_id]
    return if id.blank?

    if canonical_status_id?(id)
      row = snapshot_reply_parent(id)
      if row != :stock
        @thread = visible_reply_parent(row)
        return
      end
    end

    @thread = Status.find(id)
    authorize(@thread, :show?)
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    render json: { error: I18n.t('statuses.errors.in_reply_not_found') }, status: 404
  end

  def snapshot_reply_parent(id)
    viewer = current_account
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NativeStatusContextQueries::RootStatus.call(db, id: id.to_i, viewer_id: viewer.id, viewer_domain: viewer.domain)
    rescue Qsql::SchemaMismatch, PG::Error, Mastodon::Persistence::StatementInvalid => e
      raise unless QsqlReadFallback.recoverable?(e, db)

      :stock
    end
  end

  def visible_reply_parent(row)
    # Check visibility and hydrate the parent from the very same snapshot.
    raise Mastodon::Persistence::RecordNotFound unless row&.allowed

    Status.instantiate(row.to_h.stringify_keys.except('allowed'))
  end

  def canonical_status_id?(id)
    (id.is_a?(String) || id.is_a?(Integer)) && id.to_s.match?(/\A[1-9]\d{0,18}\z/) && id.to_i < (2**63)
  end

  def set_quoted_status
    id = status_params[:quoted_status_id]
    return if id.blank?

    @quoted_status = Status.find(id).proper
    authorize(@quoted_status, :quote?) if @quoted_status.present?
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    # TODO: distinguish between non-existing and non-quotable posts
    render json: { error: I18n.t('statuses.errors.quoted_status_not_found') }, status: 404
  end

  def check_statuses_limit
    raise(Mastodon::ValidationError) if status_ids.size > DEFAULT_STATUSES_LIMIT
  end

  def status_ids
    Array(statuses_params[:id]).uniq.map(&:to_i)
  end

  def statuses_params
    params.permit(id: [])
  end

  def status_params
    @status_params ||= params.permit(
      :status,
      :in_reply_to_id,
      :quoted_status_id,
      :quote_approval_policy,
      :sensitive,
      :spoiler_text,
      :visibility,
      :language,
      :scheduled_at,
      allowed_mentions: [],
      media_ids: [],
      media_attributes: [
        :id,
        :thumbnail,
        :description,
        :focus,
      ],
      poll: [
        :multiple,
        :hide_totals,
        :expires_in,
        options: [],
      ]
    )
  end

  def serializer_for_status
    @status.is_a?(NativeScheduledStatus::Status) ? REST::ScheduledStatusSerializer : REST::StatusSerializer
  end

  def unexpected_accounts_error_json(error)
    {
      error: error.message,
      unexpected_accounts: serialized_accounts(error.accounts),
    }
  end

  def serialized_accounts(accounts)
    ActiveModel::Serializer::CollectionSerializer.new(accounts, serializer: REST::AccountSerializer, scope_name: :current_user, scope: current_user)
  end
end
