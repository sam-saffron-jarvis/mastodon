# frozen_string_literal: true

class Api::V1::Accounts::EndorsementsController < Api::V1::Accounts::BaseController
  include Api::RequestTokenSnapshot
  include Authorization

  before_action -> { authorize_if_got_token! :read, :'read:accounts' }, only: :index
  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, except: :index
  before_action :require_user!, except: :index
  before_action :set_account
  before_action :set_endorsed_accounts, only: :index
  after_action :insert_pagination_headers, only: :index

  def index
    cache_if_unauthenticated!
    render json: @endorsed_accounts, each_serializer: REST::AccountSerializer
  end

  def create
    AccountPin.endorse!(current_account, @account)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships_presenter
  end

  def destroy
    AccountPin.unendorse!(current_account, @account)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships_presenter
  end

  private

  def request_snapshot_allowed?
    NativeProfileConnections.request?(request)
  end

  def set_endorsed_accounts
    @endorsed_accounts = @account.unavailable? ? [] : paginated_endorsed_accounts
  end

  def paginated_endorsed_accounts
    AccountPin.visible_endorsement_page(
      @account.id,
      limit: limit_param(DEFAULT_ACCOUNTS_LIMIT),
      max_id: params[:max_id],
      since_id: params[:since_id]
    )
  end

  def relationships_presenter
    AccountRelationshipsPresenter.new([@account], current_user.account_id)
  end

  def next_path
    api_v1_account_endorsements_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_account_endorsements_url pagination_params(since_id: pagination_since_id) unless @endorsed_accounts.empty?
  end

  def pagination_collection
    @endorsed_accounts
  end

  def records_continue?
    @endorsed_accounts.size == limit_param(DEFAULT_ACCOUNTS_LIMIT)
  end
end
