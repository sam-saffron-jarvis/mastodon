# frozen_string_literal: true

class Api::V1::Statuses::FavouritedByAccountsController < Api::V1::Statuses::BaseController
  include Api::StatusInteractionAuth

  before_action -> { authorize_if_got_token! :read, :'read:accounts' }
  after_action :insert_pagination_headers

  def index
    cache_if_unauthenticated!
    @accounts = load_accounts
    render json: @accounts, each_serializer: REST::AccountSerializer
  end

  private

  def load_accounts
    favourites = FavouriteRepository::TABLE
    scope = Account.without_suspended
      .joins('INNER JOIN favourites ON favourites.account_id = accounts.id')
      .where(favourites[:status_id].eq(@status.id))
    scope = scope.not_excluded_by_account(current_account) if current_account
    scope = scope.where(favourites[:id].lt(FavouriteRepository.cursor(params[:max_id]))) if params[:max_id].present?
    scope = scope.where(favourites[:id].gt(FavouriteRepository.cursor(params[:since_id]))) if params[:since_id].present?
    scope.select('accounts.*', 'favourites.id AS favourite_cursor')
      .eager_load(:account_stat, :user)
      .order(favourites[:id].desc)
      .limit(limit_param(DEFAULT_ACCOUNTS_LIMIT)).to_a
  end

  def next_path
    api_v1_status_favourited_by_index_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_status_favourited_by_index_url pagination_params(since_id: pagination_since_id) unless @accounts.empty?
  end

  def pagination_max_id
    @accounts.last['favourite_cursor']
  end

  def pagination_since_id
    @accounts.first['favourite_cursor']
  end

  def records_continue?
    @accounts.size == limit_param(DEFAULT_ACCOUNTS_LIMIT)
  end
end
