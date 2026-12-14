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
    parts = []
    binds = { status_id: @status.id, limit: limit_param(DEFAULT_ACCOUNTS_LIMIT) }
    if current_account
      parts << :exclude_accounts
      binds[:excluded_account_ids] = current_account.excluded_from_timeline_account_ids
      parts << :exclude_domains
      binds[:excluded_domains] = current_account.excluded_from_timeline_domains
    end
    if params[:max_id].present?
      cursor = FavouriteRepository.cursor(params[:max_id])
      if cursor
        parts << :max_id
        binds[:max_id] = cursor
      end
    end
    if params[:since_id].present?
      cursor = FavouriteRepository.cursor(params[:since_id])
      if cursor
        parts << :since_id
        binds[:since_id] = cursor
      end
    end
    query = parts.empty? ? StatusGraphQueries::FavouritedByAccounts : StatusGraphQueries::FavouritedByAccounts.variant(*parts)
    rows = Status.read { |db| query.call(db, **binds) }
    @pagination_max_id = rows.last&.favourite_cursor
    @pagination_since_id = rows.first&.favourite_cursor
    rows.map { |row| Account.instantiate(row.to_h.stringify_keys) }
  end

  def next_path
    api_v1_status_favourited_by_index_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_status_favourited_by_index_url pagination_params(since_id: pagination_since_id) unless @accounts.empty?
  end

  def pagination_max_id
    @pagination_max_id
  end

  def pagination_since_id
    @pagination_since_id
  end

  def records_continue?
    @accounts.size == limit_param(DEFAULT_ACCOUNTS_LIMIT)
  end
end
