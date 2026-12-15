# frozen_string_literal: true

class Api::V1::DomainBlocksController < Api::BaseController
  include Api::NativeWriteExperiment

  BLOCK_LIMIT = 100

  before_action -> { doorkeeper_authorize! :follow, :read, :'read:blocks' }, only: :show
  before_action -> { doorkeeper_authorize! :follow, :write, :'write:blocks' }, except: :show
  before_action :require_user!
  after_action :insert_pagination_headers, only: :show

  def show
    @blocks = load_domain_blocks
    render json: @blocks.map(&:domain)
  end

  def create
    domain = domain_block_params[:domain]
    blocked = !Mastodon::QsqlRuntime.ar_free? && native_write(:domain_block) { NativeGraphWrite.new(current_account).block_domain(domain) }
    current_account.block_domain!(domain) unless blocked
    AfterAccountDomainBlockWorker.perform_async(current_account.id, domain)
    render_empty
  end

  def destroy
    domain = domain_block_params[:domain]
    unblocked = !Mastodon::QsqlRuntime.ar_free? && native_write(:domain_unblock) { NativeGraphWrite.new(current_account).unblock_domain(domain) }
    current_account.unblock_domain!(domain) unless unblocked
    render_empty
  end

  private

  def load_domain_blocks
    AccountDomainBlock.page_for_account(
      current_account.id,
      limit: limit_param(BLOCK_LIMIT),
      max_id: params[:max_id],
      since_id: params[:since_id]
    )
  end

  def next_path
    api_v1_domain_blocks_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_domain_blocks_url pagination_params(since_id: pagination_since_id) unless @blocks.empty?
  end

  def pagination_collection
    @blocks
  end

  def records_continue?
    @blocks.size == limit_param(BLOCK_LIMIT)
  end

  def domain_block_params
    params.permit(:domain)
  end
end
