# frozen_string_literal: true

class Api::V1::Accounts::LookupController < Api::BaseController
  include Api::NativePolledRead

  before_action -> { authorize_if_got_token! :read, :'read:accounts' }

  def show
    payload = native_polled_read(:account_lookup, %w(acct)) do
      NativePolledRead.lookup(params[:acct], viewer_id: current_account&.id, configuration: self)
    end
    raise Mastodon::Persistence::RecordNotFound if payload == :missing

    set_account unless payload
    cache_if_unauthenticated!
    return render json: payload if payload

    render json: @account, serializer: REST::AccountSerializer
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_account_lookup_auth
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeApiAuth.account_lookup_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_account_lookup_auth = true
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_account_lookup_auth && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def set_account
    @account = ResolveAccountService.new.call(params[:acct], skip_webfinger: true) || raise(Mastodon::Persistence::RecordNotFound)
    raise Mastodon::Persistence::RecordNotFound if @account.deleted?
  rescue Addressable::URI::InvalidURIError
    raise(Mastodon::Persistence::RecordNotFound)
  end
end
