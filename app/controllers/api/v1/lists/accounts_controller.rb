# frozen_string_literal: true

class Api::V1::Lists::AccountsController < Api::BaseController
  MEMBER_CURSOR_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  private_constant :MEMBER_CURSOR_TYPE

  before_action -> { doorkeeper_authorize! :read, :'read:lists' }, only: [:show]
  before_action -> { doorkeeper_authorize! :write, :'write:lists' }, except: [:show]

  before_action :require_user!
  before_action :set_list

  after_action :insert_pagination_headers, only: :show

  def show
    @accounts = load_accounts
    render json: @accounts, each_serializer: REST::AccountSerializer
  end

  def create
    AddAccountsToListService.new.call(@list, Account.find(account_ids))
    render_empty
  end

  def destroy
    RemoveAccountsFromListService.new.call(@list, Account.where(id: account_ids))
    render_empty
  end

  private

  def set_list
    @list = Lists::List.find_owned!(current_user.account_id, params[:list_id])
  end

  def load_accounts
    rows = unlimited? ? list_members : list_member_page
    accounts = rows.map { |row| Account.instantiate(row.to_h.transform_keys!(&:name)) }
    ActiveRecord::Associations::Preloader.new(records: accounts, associations: [:account_stat, :user]).call unless accounts.empty?
    accounts
  end

  # Stock limit=0 arm: no order and no limit.
  def list_members
    ListQueries.db { |db| ListQueries::Members.call(db, list_id: @list.id) }
  end

  def list_member_page
    parts = []
    binds = { list_id: @list.id, limit: limit_param(DEFAULT_ACCOUNTS_LIMIT) }

    if (max_id = params[:max_id]).present?
      parts << :before
      binds[:max_id] = MEMBER_CURSOR_TYPE.serialize(max_id)
    end

    if (since_id = params[:since_id]).present?
      parts << :after
      binds[:since_id] = MEMBER_CURSOR_TYPE.serialize(since_id)
    end

    # Stock serializes both cursors in order before a NULL comparison can
    # empty the page. The second cursor can still raise an int8 range error.
    return [] if binds.value?(nil)

    ListQueries.db { |db| ListQueries::MemberPage.variant(*parts).call(db, **binds) }
  end

  def account_ids
    Array(resource_params[:account_ids])
  end

  def resource_params
    params.permit(account_ids: [])
  end

  def next_path
    return if unlimited?

    api_v1_list_accounts_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    return if unlimited?

    api_v1_list_accounts_url pagination_params(since_id: pagination_since_id) unless @accounts.empty?
  end

  def pagination_collection
    @accounts
  end

  def records_continue?
    @accounts.size == limit_param(DEFAULT_ACCOUNTS_LIMIT)
  end

  def unlimited?
    params[:limit] == '0'
  end
end
