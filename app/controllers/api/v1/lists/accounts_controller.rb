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

  def doorkeeper_token
    return @doorkeeper_token if @native_list_accounts_id
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)

    id = case action_name
         when 'show' then NativeListAccounts.request_id(request)
         when 'create' then NativeListAccounts.add_request_id(request)
         when 'destroy' then NativeListAccounts.remove_request_id(request)
         end
    return super unless id

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_list_accounts_id = id
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_list_accounts_id && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def set_list
    account_id = current_user.account_id
    if @native_list_accounts_id
      owner_lookup = HomeTimelineDatabase.read_status_creation(ApplicationRecord) do |db|
        [ListQueries::OwnedById.call(db, account_id:, id: @native_list_accounts_id)]
      end
      if owner_lookup
        @list = Lists::List.from_row(owner_lookup.first) || raise(Mastodon::Persistence::RecordNotFound)
        return
      end
    end

    @list = Lists::List.find_owned!(account_id, params[:list_id])
  end

  def load_accounts
    rows = unlimited? ? list_members : list_member_page
    accounts = rows.map { |row| Account.instantiate(row.to_h.transform_keys!(&:name)) }
    return accounts if accounts.empty?

    ids = accounts.map(&:id)
    stats = AccountStat.read { |db| AccountStatQueries::Collection.variant(:account_ids).call(db, account_ids: ids) }
    stats_by_account = stats.map { |row| AccountStat.instantiate(row.attributes) }.index_by(&:account_id)
    users_by_account = User.where(account_id: ids).index_by(&:account_id)
    accounts.each do |account|
      account.preload_account_stat(stats_by_account[account.id])
      account.preload_user(users_by_account[account.id])
    end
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
