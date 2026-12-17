# frozen_string_literal: true

class Api::V1::Accounts::FollowingAccountsController < Api::V1::Accounts::BaseController
  include Api::RequestTokenSnapshot

  before_action -> { authorize_if_got_token! :read, :'read:accounts' }
  before_action :set_account
  after_action :insert_pagination_headers

  def index
    cache_if_unauthenticated!
    @accounts = load_accounts
    render json: @accounts, each_serializer: REST::AccountSerializer
  end

  private

  def request_snapshot_allowed?
    NativeProfileConnections.request?(request)
  end

  def load_accounts
    return [] if hide_results?

    @page = AccountProfiles::Connections.page(
      :following, @account, current_account,
      limit: limit_param(DEFAULT_ACCOUNTS_LIMIT), max_id: params[:max_id], since_id: params[:since_id]
    )
    @page.accounts
  end

  def hide_results?
    @account.unavailable? || (@account.hides_following? && current_account&.id != @account.id) || (current_account && @account.blocking?(current_account))
  end

  def next_path
    api_v1_account_following_index_url pagination_params(max_id: @page.max_id) if @page && records_continue?
  end

  def prev_path
    api_v1_account_following_index_url pagination_params(since_id: @page.since_id) unless @accounts.empty?
  end

  def records_continue?
    @accounts.size == limit_param(DEFAULT_ACCOUNTS_LIMIT)
  end
end
