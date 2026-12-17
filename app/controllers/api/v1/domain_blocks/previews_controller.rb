# frozen_string_literal: true

class Api::V1::DomainBlocks::PreviewsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :follow, :write, :'write:blocks' }
  before_action :require_user!
  before_action :set_domain
  before_action :set_domain_block_preview

  def show
    render json: @domain_block_preview, serializer: REST::DomainBlockPreviewSerializer
  end

  private

  def set_domain
    @domain = TagManager.instance.normalize_domain(params[:domain])
  end

  def set_domain_block_preview
    @domain_block_preview = with_read_replica do
      counts = AccountDomainBlock.preview_counts(current_account.id, @domain)
      DomainBlockPreviewPresenter.new(following_count: counts.following_count, followers_count: counts.followers_count)
    end
  end
end
