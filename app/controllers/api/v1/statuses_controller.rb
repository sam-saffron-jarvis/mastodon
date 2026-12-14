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
    idempotency = request.headers['Idempotency-Key']
    native_keyed_create = idempotency.present? && NativeApiAuth.status_creation_request?(request) && native_status_creation_request?(doorkeeper_token)
    plain = (idempotency.blank? || native_keyed_create) && plain_status_write_response?(values)
    poll = idempotency.blank? && plain_poll_status_write?(values)
    scheduled_plain = idempotency.blank? && plain_scheduled_status_write?(values)
    photo = idempotency.blank? && photo_status_write?(values)
    quote_insert = native_quote_status_insert?(values)
    service = PostStatusService.new
    @status = service.call(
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
      application: status_creation_application(plain || scheduled_plain || native_keyed_create || @standalone_reply_candidate || photo || poll, quote_insert:),
      poll: values[:poll],
      allowed_mentions: values[:allowed_mentions],
      idempotency:,
      with_rate_limit: true,
      native_plain_commit: plain || @standalone_reply_candidate,
      native_plain_schedule: scheduled_plain,
      native_quote_status_insert: quote_insert,
      native_keyed_create:,
      native_photo_commit: photo,
      native_poll_commit: poll
    )

    standalone_poll = service.standalone_poll_created?
    standalone_reply = @standalone_reply_candidate && service.standalone_status?
    relationships = create_response_relationships(service.native_plain_response? || service.standalone_photo? || standalone_reply || standalone_poll, lease_connection: !quote_insert)
    NativeStatusPollRender.attach(@status) if standalone_poll && relationships&.direct?
    quote_render = NativeQuoteRender.for(@status, @quoted_status, current_account) if quote_insert
    render json: @status, serializer: serializer_for_status, relationships:, native_status_writer: relationships&.direct?, quote_render:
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
    StatusPin.find_by(status: @status)&.destroy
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

  def find_bearer_owner(token)
    return super unless action_name == 'create' && native_status_creation_request?(token) && token.resource_owner_id
    return super unless NativeApiAuth.status_create_owner_connection?

    NativeApiAuth.status_create_owner(token)
  end

  def track_access_token_last_use(token)
    if @native_status_show_id && token.resource_owner_id && @current_user&.account
      return NativeApiAuth.track_guarded_last_use(token, request)
    end

    return super unless action_name == 'create' && native_status_creation_request?(token) && token.resource_owner_id

    NativeApiAuth.track_status_create_last_use(token, request)
  end

  def status_creation_application(native_lookup, quote_insert:)
    token = doorkeeper_token
    return token.application if plain_status_runtime?
    return NativeApiAuth.quote_create_application(token) if !native_lookup && quote_insert
    return token.application unless native_lookup && native_status_creation_request?(token)

    NativeApiAuth.status_create_application(token)
  end

  def plain_status_runtime?
    Status.respond_to?(:plain_record?) && Status.plain_record?
  end

  def native_status_creation_request?(token)
    request.post? && request.path_info == '/api/v1/statuses' && request.get_header('HTTP_COOKIE').blank? && token.instance_of?(Doorkeeper::AccessToken)
  end

  def create_response_relationships(plain, lease_connection: true)
    if native_write_enabled?
      native_write(:status_create, lease_connection:) { NativeWriteStatusRelationships.for(@status, current_account) if plain }
    elsif plain
      NativeWriteStatusRelationships.for(@status, current_account)
    end
  rescue NativeWriteStatusRelationships::ReadError
    # The post and its jobs already committed; only fall back to stock rendering.
    ActiveSupport::Notifications.instrument('native.write_spike', endpoint: :status_create, path: :stock, reason: :read_error) if native_write_enabled?
    nil
  end

  def native_quote_status_insert?(values)
    return false if plain_status_runtime?
    return false unless @quoted_status && (@native_quote_default || native_write_enabled?)
    return false unless NativeApiAuth.status_creation_request?(request) && native_status_creation_request?(doorkeeper_token)
    return false unless plain_local_quote_request?(values, @quoted_status)
    return false unless ActiveRecord.default_timezone == :utc && Status.current_role == :writing && !Status.current_preventing_writes

    pool = Status.connection_pool
    pool.equal?(Quote.connection_pool) && !pool.active_connection&.transaction_open?
  end

  def plain_local_quote_request?(values, target)
    plain_quote_request?(values) && values[:quoted_status_id].to_s == target.id.to_s &&
      target.local? && target.public_visibility? && !target.reply?
  end

  def plain_quote_request?(values)
    return false if request.get_header('HTTP_IDEMPOTENCY_KEY')
    return false unless (params.keys - %w(controller action status language visibility quoted_status_id)).empty?
    return false unless values[:language].nil? || values[:language].is_a?(String)
    return false unless values[:visibility].nil? || values[:visibility] == 'public'

    PostStatusService::StandalonePlainCreation.plain_reply_text?(values[:status])
  end

  def plain_status_write_response?(values)
    return false unless values.each_key.all? { |key| key == 'status' || key == 'language' || key == 'visibility' }

    plain_status_write_text?(values)
  end

  def plain_poll_status_write?(values)
    reply = values.key?(:in_reply_to_id)
    return false if reply && !@standalone_reply_candidate

    allowed_keys = reply ? %w(status language visibility poll in_reply_to_id) : %w(status language visibility poll)
    values[:poll].is_a?(ActionController::Parameters) && values[:poll].present? &&
      values.each_key.all? { |key| allowed_keys.include?(key) } && plain_status_write_text?(values) &&
      Extractor.extract_hashtags(values[:status].strip).empty? && Extractor.extract_urls_with_indices(values[:status]).empty? &&
      NativeApiAuth.status_creation_request?(request)
  end

  def plain_scheduled_status_write?(values)
    values[:scheduled_at].is_a?(String) && values[:scheduled_at].present? &&
      values.each_key.all? { |key| %w(status language visibility scheduled_at).include?(key) } &&
      plain_status_write_text?(values) && NativeApiAuth.status_creation_request?(request)
  end

  def photo_status_write?(values)
    return false unless values[:media_ids].is_a?(Array) && values[:media_ids].size == 1 && values[:status].present?
    return false unless params.keys.all? { |key| %w(controller action status media_ids visibility).include?(key) }
    return false if native_write_enabled? # The experimental response path takes a Rails lease.

    plain_status_write_text?(values) && NativeApiAuth.status_creation_request?(request) && HomeTimelineDatabase.status_photo_creation_writer_available?
  end

  def plain_status_write_text?(values)
    text = values[:status]
    visibility = values[:visibility]
    text.is_a?(String) && !text.match?(%r{[#@:/]}) && (visibility.nil? || visibility == 'public')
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
    @standalone_reply_candidate = false
    id = status_params[:in_reply_to_id]
    return if id.blank?

    if canonical_status_id?(id)
      if standalone_reply_request?
        row = direct_reply_parent(id)
        if row != :stock
          @thread = visible_reply_parent(row)
          @standalone_reply_candidate = PostStatusService::StandalonePlainCreation.reply_parent?(@thread)
          return
        end
      else
        # Preserve the existing lookup for creates outside the standalone lane.
        @thread = visible_reply_parent(Qsql.source.with(connection_owner: ApplicationRecord) { |db| reply_parent_row(db, id) })
        return
      end
    end

    @thread = Status.find(id)
    authorize(@thread, :show?)
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    render json: { error: I18n.t('statuses.errors.in_reply_not_found') }, status: 404
  end

  def standalone_reply_request?
    return false if plain_status_runtime?
    return false unless NativeApiAuth.status_creation_request?(request) && native_status_creation_request?(doorkeeper_token)
    return false if request.get_header('HTTP_IDEMPOTENCY_KEY')
    return false unless (params.keys - %w(controller action status language visibility in_reply_to_id poll)).empty?
    return false if params.key?(:poll) && !(params[:poll].is_a?(ActionController::Parameters) && params[:poll].present?)
    return false unless params[:language].nil? || params[:language].is_a?(String)
    return false unless params[:visibility].nil? || params[:visibility] == 'public'
    return false unless PostStatusService::StandalonePlainCreation.plain_reply_text?(status_params[:status])
    return false unless (status_params[:visibility] || current_user.setting_default_privacy).to_s == 'public' && !current_account.silenced?

    PostStatusService::StandalonePlainCreation.reply_candidate?(current_account)
  end

  def direct_reply_parent(id)
    HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      reply_parent_row(db, id)
    rescue Qsql::SchemaMismatch, PG::Error, Mastodon::Persistence::StatementInvalid => e
      raise unless QsqlReadFallback.recoverable?(e, db)

      :stock
    end
  end

  def reply_parent_row(db, id)
    viewer = current_account
    NativeStatusContextQueries::RootStatus.call(db, id: id.to_i, viewer_id: viewer.id, viewer_domain: viewer.domain)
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

    # Keep the boost's association read and Pundit in their stock positions.
    # Do not attach policy facts to the target used for post-commit acceptance.
    @quoted_status = requested_quote_status(id).proper
    authorize(@quoted_status, :quote?) if @quoted_status.present?
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    # TODO: distinguish between non-existing and non-quotable posts
    render json: { error: I18n.t('statuses.errors.quoted_status_not_found') }, status: 404
  end

  def requested_quote_status(id)
    default = default_quote_request?(id)
    return Status.find(id) unless default || native_quote_target_read?(id)

    # Distinguish a successful miss from an unavailable or recoverably failed read.
    result = HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      begin
        [NativeStatusCreationQueries::RequestedQuoteStatus.call(db, id: id.to_i)]
      rescue Qsql::SchemaMismatch, PG::Error, Mastodon::Persistence::StatementInvalid => e
        raise unless QsqlReadFallback.recoverable?(e, db)

        nil
      end
    end
    return Status.find(id) unless result

    row = result.first
    raise Mastodon::Persistence::RecordNotFound unless row

    Status.instantiate(row.to_h.stringify_keys).tap do |status|
      next if status.reblog? || status.account_id == current_account.id
      next unless plain_local_quote_request?(status_params, status)

      NativeQuoteCreationReads.attach_target(status)
      @native_quote_default = default
    end
  end

  def default_quote_request?(id)
    return false if plain_status_runtime?
    return false unless canonical_status_id?(id) && plain_quote_request?(status_params)
    return false unless NativeApiAuth.status_creation_request?(request) && native_status_creation_request?(doorkeeper_token)
    return false unless request.script_name.empty? && request.query_string.empty? && request.media_type == 'application/json'
    return false if request.get_header('rack.methodoverride.original_method') || request.get_header('HTTP_X_HTTP_METHOD_OVERRIDE')
    authorization = request.get_header('HTTP_AUTHORIZATION')
    return false unless authorization.is_a?(String) && authorization.start_with?('Bearer ') && NativeApiAuth.supported_token?(authorization.delete_prefix('Bearer '))
    return false unless HomeTimelineDatabase.default_quote_creation_available? && current_account.local?

    ActiveRecord.query_transformers.empty? && !Status.current_scope && !Status.global_current_scope && Status.scope_for_association.values == Status.unscoped.recent.kept.values
  end

  def native_quote_target_read?(id)
    return false if plain_status_runtime?

    ENV['QSQL_QUOTE_TARGET_EXPERIMENT'] == '1' && request.headers['X-Qsql-Quote-Target'] == '1' &&
      canonical_status_id?(id) && NativeApiAuth.status_creation_request?(request) && native_status_creation_request?(doorkeeper_token) &&
      !Status.current_scope && !Status.global_current_scope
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
