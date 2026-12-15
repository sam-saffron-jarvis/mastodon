# frozen_string_literal: true

class Api::V1::BlocksController < Api::BaseController
  include Api::AccountSafetyIndexAuth

  before_action -> { doorkeeper_authorize! :follow, :read, :'read:blocks' }
  before_action :require_user!
  after_action :insert_pagination_headers

  def index
    @accounts = load_accounts
    render json: @accounts, each_serializer: REST::AccountSerializer
  end

  private

  def load_accounts
    Relationships::Blocks::Page.target_accounts(paginated_blocks)
  end

  def paginated_blocks
    @paginated_blocks ||= Relationships::Blocks::Page.load(
      current_account.id,
      limit: limit_param(DEFAULT_ACCOUNTS_LIMIT),
      max_id: params[:max_id],
      since_id: params[:since_id]
    )
  end

  def next_path
    api_v1_blocks_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_blocks_url pagination_params(since_id: pagination_since_id) unless paginated_blocks.empty?
  end

  def pagination_collection
    paginated_blocks
  end

  def records_continue?
    paginated_blocks.size == limit_param(DEFAULT_ACCOUNTS_LIMIT)
  end
end
