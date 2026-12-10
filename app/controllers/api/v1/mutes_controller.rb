# frozen_string_literal: true

class Api::V1::MutesController < Api::BaseController
  before_action -> { doorkeeper_authorize! :follow, :read, :'read:mutes' }
  before_action :require_user!
  after_action :insert_pagination_headers

  def index
    @accounts = load_accounts
    render json: @accounts, each_serializer: REST::MutedAccountSerializer, mute_expires_at: live_expires_at
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_mutes_index_auth
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeApiAuth.mutes_index_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_mutes_index_auth = true
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_mutes_index_auth && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def load_accounts
    return [] if paginated_mutes.empty?

    accounts_by_id = Account
      .where(id: paginated_mutes.map(&:target_account_id))
      .eager_load(:account_stat, :user)
      .index_by(&:id)

    paginated_mutes.filter_map { |mute| accounts_by_id[mute.target_account_id] }
  end

  # The page rows already hold the mute expiry the serializer used to re-read.
  def live_expires_at
    now = Time.now.utc

    paginated_mutes.to_h do |mute|
      expires_at = mute.expires_at
      expires_at = nil if expires_at && expires_at < now
      [mute.target_account_id, expires_at]
    end
  end

  def paginated_mutes
    @paginated_mutes ||= NativeMute.page(
      current_account.id,
      limit_param(DEFAULT_ACCOUNTS_LIMIT),
      params[:max_id],
      params[:since_id]
    )
  end

  def next_path
    api_v1_mutes_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_mutes_url pagination_params(since_id: pagination_since_id) unless paginated_mutes.empty?
  end

  def pagination_collection
    paginated_mutes
  end

  def records_continue?
    paginated_mutes.size == limit_param(DEFAULT_ACCOUNTS_LIMIT)
  end
end
