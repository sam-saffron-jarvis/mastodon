# frozen_string_literal: true

class Api::V1::AccountsController < Api::BaseController
  include DeprecationConcern
  include RegistrationHelper
  include Api::NativeWriteExperiment

  before_action -> { authorize_if_got_token! :read, :'read:accounts' }, except: [:create, :follow, :unfollow, :remove_from_followers, :block, :unblock, :mute, :unmute]
  before_action -> { doorkeeper_authorize! :follow, :write, :'write:follows' }, only: [:follow, :unfollow, :remove_from_followers]
  before_action -> { doorkeeper_authorize! :follow, :write, :'write:mutes' }, only: [:mute, :unmute]
  before_action -> { doorkeeper_authorize! :follow, :write, :'write:blocks' }, only: [:block, :unblock]
  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, only: [:create]

  before_action :require_user!, except: [:index, :show, :create]
  before_action :require_client_credentials!, only: [:create]
  before_action :set_account, except: [:index, :create, :show]
  before_action :set_accounts, only: [:index]
  before_action :check_account_approval, except: [:index, :create, :show]
  before_action :check_account_confirmation, except: [:index, :create, :show]
  before_action :check_enabled_registrations, only: [:create]
  before_action :check_accounts_limit, only: [:index]
  before_action :check_following_self, only: [:follow]

  skip_before_action :require_authenticated_user!, only: :create

  UNFOLLOW_PATH = %r{\A/api/v1/accounts/([1-9][0-9]{0,18})/unfollow\z}
  private_constant :UNFOLLOW_PATH

  override_rate_limit_headers :follow, family: :follows

  deprecate_api '2026-10-01', only: :create

  def index
    render json: @accounts, each_serializer: REST::AccountSerializer
  end

  def show
    payload = native_account_show
    raise Mastodon::Persistence::RecordNotFound if payload == :missing
    unless payload
      set_account
      check_account_approval
      check_account_confirmation
    end
    cache_if_unauthenticated!
    return render json: payload if payload

    render json: @account, serializer: REST::AccountSerializer
  end

  def create
    token    = AppSignUpService.new.call(doorkeeper_token.application, request.remote_ip, account_params)
    response = Doorkeeper::OAuth::TokenResponse.new(token)

    headers.merge!(response.headers)

    self.response_body = response.body.to_json
    self.status        = response.status
  rescue Mastodon::Persistence::RecordInvalid => e
    render json: ValidationErrorFormatter.new(e, 'account.username': :username, 'invite_request.text': :reason).as_json, status: 422
  end

  def follow
    follow  = follow_account
    options = @account.locked? || current_user.account.silenced? ? {} : { following_map: { @account.id => { reblogs: follow.show_reblogs?, notify: follow.notify?, languages: follow.languages } }, requested_map: { @account.id => false } }

    if @native_follow_inserted
      presenter = NativeFollowReads.relationships(@account, current_user.account_id, standalone: @standalone_follow_target_read, **options)
    end
    render json: @account, serializer: REST::RelationshipSerializer, relationships: presenter || relationships(**options)
  end

  def block
    BlockService.new.call(current_user.account, @account)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships
  end

  def mute
    MuteService.new.call(current_user.account, @account, notifications: truthy_param?(:notifications), duration: params[:duration].to_i)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships
  end

  def unfollow
    # The service owns the lock and callbacks for both delete paths, even for no-ops.
    typed_delete = native_unfollow_delete?
    native_write(:account_unfollow) { nil } unless typed_delete || Mastodon::QsqlRuntime.ar_free?
    UnfollowService.new.call(current_user.account, @account, native_delete: typed_delete)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships
  end

  def remove_from_followers
    RemoveFromFollowersService.new.call(current_user.account, @account)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships
  end

  def unblock
    UnblockService.new.call(current_user.account, @account)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships
  end

  def unmute
    UnmuteService.new.call(current_user.account, @account)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships
  end

  private

  def native_unfollow_delete?
    return false unless HomeTimelineDatabase.direct_available? && ENV.fetch('QSQL_UNFOLLOW_NATIVE_DELETE', '1') == '1'
    return false if request.get_header('HTTP_X_QSQL_WRITE') == '1' && native_write_enabled?
    return false unless NativeApiAuth.canonical_bodyless_bearer?(request)
    return false unless %w(SCRIPT_NAME QUERY_STRING HTTP_CONTENT_ENCODING CONTENT_ENCODING).all? { |header| request.get_header(header).to_s.empty? }
    return false unless request.post? && request.path_info.ascii_only?

    path = request.path_info
    return false unless request.get_header('REQUEST_URI') == path && [nil, path].include?(request.get_header('ORIGINAL_FULLPATH'))

    id = path[UNFOLLOW_PATH, 1]
    id && request.path_parameters[:id] == id && request.parameters['id'] == id &&
      request.request_parameters.empty? && doorkeeper_token&.resource_owner_id == current_user.id
  end

  def doorkeeper_token
    return @doorkeeper_token if @default_follow_snapshot || @native_account_action_auth
    return super if defined?(@doorkeeper_token)
    return account_action_token { super } if action_name.in?(%w(mute unmute block unblock))
    return super unless action_name == 'follow' && NativeApiAuth.default_follow_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    # Rack supplies only the stock token snapshot. Owner resolution still
    # happens lazily at current_resource_owner, and target lookup at set_account.
    @default_follow_snapshot = true
    load_request_snapshot(snapshot, direct: true, status_create: false, account_follow: true)
  end

  def account_action_token
    return yield unless NativeApiAuth.request_snapshot_present?(request) && NativeAccountActionAuth.request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return yield unless snapshot

    @native_account_action_auth = true
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return NativeApiAuth.track_guarded_last_use(token, request) if @native_account_action_auth && token.resource_owner_id

    if action_name == 'follow' && @direct_api_auth
      if standalone_follow_boundaries? && @native_api_auth_lookup.token.equal?(token) &&
         !Doorkeeper::AccessToken.global_current_scope && HomeTimelineDatabase.status_creation_reader_available?(Doorkeeper::AccessToken)
        return NativeApiAuth.track_status_create_last_use(token, request)
      end

      return token.update_last_used(request)
    end

    super
  end

  def standalone_follow_boundaries?
    return false unless action_name == 'follow' && @direct_api_auth

    if @default_follow_snapshot
      return @native_api_auth_lookup.complete_local_follow_owner? && HomeTimelineDatabase.default_follow_write_available?
    end

    ENV['QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT'] == '1' && NativeApiAuth.account_follow_request?(request) &&
      @native_api_auth_lookup.complete_local_follow_owner? && HomeTimelineDatabase.follow_creation_writer_available?
  end

  def follow_account
    actor = current_user.account
    service = FollowService.new
    options = {
      reblogs: params.key?(:reblogs) ? truthy_param?(:reblogs) : nil,
      notify: params.key?(:notify) ? truthy_param?(:notify) : nil,
      languages: params[:languages],
      with_rate_limit: true,
      ref: params[:ref],
    }
    if Mastodon::QsqlRuntime.ar_free?
      return follow_with_plain_writer(service, actor, options) if plain_follow_writer_available?

      return service.call(actor, @account, options)
    end
    if @default_follow_snapshot && @standalone_follow_target_read && standalone_follow_boundaries?
      return service.call(actor, @account, options.merge(following_source: NativeFollowReads, policy_source: NativeFollowReads)) do |operation, value|
        follow_with_standalone_writer(actor, value, default_follow: true) if operation == :create
      end
    end
    return service.call(actor, @account, options) unless native_write_enabled?

    options[:following_source] = NativeFollowReads if @direct_api_auth
    options[:policy_source] = NativeFollowReads if @standalone_follow_target_read && standalone_follow_boundaries?
    dispatched = false
    follow = service.call(actor, @account, options) do |operation, value|
      dispatched = true
      if operation == :create
        if ENV['QSQL_FOLLOW_STANDALONE_WRITE_EXPERIMENT'] == '1' && request.post? && !request.get_header('rack.methodoverride.original_method')
          follow_with_standalone_writer(actor, value)
        else
          follow_with_native_insert(actor, value)
        end
      else
        native_write(:account_follow) { NativeGraphWrite.new(actor).update_follow_options(value, @account) }
      end
    end
    native_write(:account_follow) { nil } unless dispatched
    follow
  end

  def plain_follow_writer_available?
    # The controller has already performed stock token, owner, scope and
    # target checks. Admission only selects the writer, never an auth result.
    return false unless HomeTimelineDatabase.default_follow_write_enabled? && HomeTimelineDatabase.writes_validated_source?
    return false unless Mastodon::QsqlRuntime.current_role == :writing && !Qsql.source.transaction_open? && !replica_enabled?
    return false unless request.post? && (NativeApiAuth.canonical_bodyless_bearer?(request) || NativeApiAuth.canonical_json_bearer?(request))
    return false unless %w(SCRIPT_NAME QUERY_STRING CONTENT_ENCODING HTTP_CONTENT_ENCODING).all? { |name| request.get_header(name).to_s.empty? }

    id = request.path_parameters[:id]
    return false unless id.is_a?(String) && id.match?(/\A[1-9][0-9]{0,18}\z/) && id == params[:id]
    return false unless request.path_info == "/api/v1/accounts/#{id}/follow" && request.path_info == request.get_header('REQUEST_URI')
    return false unless [nil, request.path_info].include?(request.get_header('ORIGINAL_FULLPATH'))

    doorkeeper_token&.resource_owner_id == current_user.id
  end

  def follow_with_plain_writer(service, actor, options)
    service.call(actor, @account, options.merge(following_source: NativeFollowReads, policy_source: NativeFollowReads)) do |operation, create_options|
      next unless operation == :create

      writer = StandaloneFollowWrite.new(actor, @account, read_source: NativeFollowReads)
      next unless writer.supported?

      follow = actor.follow!(@account, **create_options, persist_follow: writer.method(:find_or_create!))
      ActiveSupport::Notifications.instrument('native.write_spike', endpoint: :account_follow, path: writer.inserted? ? :native : :stock)
      follow
    end
  end

  def follow_with_standalone_writer(actor, options, default_follow: false)
    follow = nil
    enabled = default_follow ? HomeTimelineDatabase.default_follow_write_available? : native_write_enabled?
    written = native_write(:account_follow, lease_connection: false, enabled:) do
      read_source = NativeFollowReads if @standalone_follow_target_read
      writer = StandaloneFollowWrite.new(actor, @account, read_source:)
      next unless writer.supported?

      # Account#follow! still owns option application on a finder hit or a
      # recovered conflict. Neither is a standalone insert for read dispatch.
      follow = actor.follow!(@account, **options, persist_follow: writer.method(:find_or_create!))
      writer.inserted?
    end
    @native_follow_inserted = written && @direct_api_auth
    follow
  end

  def follow_with_native_insert(actor, options)
    follow = nil
    written = native_write(:account_follow) do
      inserted = false
      follow = actor.follow!(@account, **options, on_native_insert: -> { inserted = true })
      inserted && follow.previously_new_record?
    end
    @native_follow_inserted = written && @direct_api_auth
    # A rejected guard leaves this nil. A stock save or conflict lookup inside
    # the admitted branch still returns the follow; the service must not replay it.
    follow
  end

  def native_account_show
    canonical = canonical_account_show_request?
    direct = canonical && NativeApiAuth.account_show_connection?
    return unless direct || request.get_header('HTTP_X_QSQL_NATIVE') == '1'

    ActiveSupport::Notifications.instrument('native.polled_read', endpoint: :account_show) do |event|
      id = canonical ? request.path_parameters[:id] : NativeApiAuth.opt_in_account_show_id(request)
      if id && !replica_enabled? && native_account_show_params?(id, direct:)
        source = direct ? HomeTimelineDatabase : Qsql.source
        payload = NativePolledRead.account(id.to_i, viewer_id: current_account&.id, require_functional_target: true, source:)
      end
      event[:path] = payload.nil? ? :fallback : :native
      payload
    end
  end

  def native_account_show_params?(id, direct:)
    return false unless request.request_parameters.empty? && params[:id] == id

    if direct
      (params.keys - %w(controller action id)).empty?
    else
      (params.keys - %w(controller action id format)).empty? && [nil, 'json'].include?(params[:format])
    end
  end

  def set_account
    id = params[:id]
    target = NativeFollowReads.target(current_user.account_id, id.to_i) if standalone_follow_boundaries? && id == request.path_parameters[:id]
    # Only identify the diagnostic path here. Do not carry a pair, block, or
    # pending result forward to any of the service's decision points.
    @standalone_follow_target_read = !target.nil?
    @account = target || Account.without_requested_deletion.find(id)
  end

  def set_accounts
    @accounts = Account.where(id: account_ids).without_unapproved.without_requested_deletion
  end

  def check_account_approval
    raise(Mastodon::Persistence::RecordNotFound) if @account.local? && @account.user_pending?
  end

  def check_account_confirmation
    raise(Mastodon::Persistence::RecordNotFound) if @account.local? && !@account.user_confirmed?
  end

  def check_accounts_limit
    raise(Mastodon::ValidationError) if account_ids.size > DEFAULT_ACCOUNTS_LIMIT
  end

  def check_following_self
    render json: { error: I18n.t('accounts.self_follow_error') }, status: 403 if current_user.account.id == @account.id
  end

  def relationships(**)
    AccountRelationshipsPresenter.new([@account], current_user.account_id, **)
  end

  def account_ids
    Array(accounts_params[:id]).uniq.map(&:to_i)
  end

  def accounts_params
    params.permit(id: [])
  end

  def account_params
    params.permit(:username, :email, :password, :agreement, :locale, :reason, :time_zone, :invite_code, :date_of_birth)
  end

  def invite
    Invite.find_by(code: params[:invite_code]) if params[:invite_code].present?
  end

  def check_enabled_registrations
    forbidden if ENV['SSO_ACCOUNT_SIGN_UP'].present? || !allowed_registration?(request.remote_ip, invite)
  end
end
