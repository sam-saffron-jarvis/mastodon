# frozen_string_literal: true

class Api::V1::Accounts::LookupController < Api::BaseController
  include Api::RequestTokenSnapshot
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

  def request_snapshot_allowed?
    NativeApiAuth.account_lookup_request?(request)
  end

  def set_account
    @account = ResolveAccountService.new.call(params[:acct], skip_webfinger: true) || raise(Mastodon::Persistence::RecordNotFound)
    raise Mastodon::Persistence::RecordNotFound if @account.deleted?
  rescue Addressable::URI::InvalidURIError
    raise(Mastodon::Persistence::RecordNotFound)
  end
end
