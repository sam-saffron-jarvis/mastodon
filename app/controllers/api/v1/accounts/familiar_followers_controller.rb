# frozen_string_literal: true

class Api::V1::Accounts::FamiliarFollowersController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:follows' }
  before_action :require_user!

  def index
    if @native_familiar_followers_auth
      result = native_familiar_followers { direct_familiar_followers }
      if result
        return render json: result, each_serializer: REST::FamiliarFollowersSerializer,
                      home_render_reads: HomeStatusRenderReads, home_status_page: true
      end
    elsif request.headers['X-Qsql-Native'] == '1'
      result = native_familiar_followers { familiar_followers_fallback || NativeFamiliarFollowers.load(account_ids, current_user.account_id) }
    end

    render json: result || familiar_followers.accounts, each_serializer: REST::FamiliarFollowersSerializer
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_familiar_followers_auth
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeFamiliarFollowers.scalar_request?(request) && (request.path_parameters.keys - %i(controller action)).empty?

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_familiar_followers_auth = true
    @native_api_auth_lookup = snapshot.lookup
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_familiar_followers_auth && @current_user&.account

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def familiar_followers
    accounts = Account.without_suspended.where(id: account_ids).select(:id, :hide_collections)
    FamiliarFollowersPresenter.new(accounts, current_user.account_id)
  end

  def native_familiar_followers
    ActiveSupport::Notifications.instrument('native.web_client_read', endpoint: :familiar_followers) do |event|
      result = yield
      event[:path] = result.is_a?(Symbol) ? :fallback : :native
      event[:reason] = result.is_a?(Symbol) ? result : :supported
      result unless result.is_a?(Symbol)
    end
  end

  def direct_familiar_followers
    return :unsupported_request unless NativeFamiliarFollowers.scalar_request?(request)
    return :unsupported_params unless (params.keys - %w(controller action id)).empty? && params[:id].is_a?(String) && "id=#{params[:id]}" == request.query_string
    return :unsupported_connection unless NativeFamiliarFollowers.direct_connection?

    NativeFamiliarFollowers.load_scalar(params[:id].to_i, current_user.account_id)
  end

  def familiar_followers_fallback
    return :unsupported_method unless request.get?
    writing = if Mastodon::QsqlRuntime.ar_free?
                Mastodon::QsqlRuntime.current_role == :writing && !Qsql.source.transaction_open?
              else
                ApplicationRecord.current_role == :writing && !ApplicationRecord.current_preventing_writes
              end
    return :read_replica if replica_enabled? || !writing
    return :unsupported_params unless (params.keys - %w(controller action format id)).empty? && [nil, 'json'].include?(params[:format])
    return :unsupported_account_id unless Array(params[:id]).all? { |id| id.is_a?(String) && id.match?(/\A[1-9]\d{0,18}\z/) && id.to_i < 2**63 }

    nil
  end

  def account_ids
    Array(params[:id]).map(&:to_i)
  end
end
