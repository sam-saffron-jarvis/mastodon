# frozen_string_literal: true

class Api::V1::Statuses::ReblogsController < Api::V1::Statuses::BaseController
  include Redisable
  include Lockable

  before_action -> { doorkeeper_authorize! :write, :'write:statuses' }
  before_action :require_user!
  before_action :set_reblog, only: [:create]
  skip_before_action :set_status

  override_rate_limit_headers :create, family: :statuses

  def create
    with_redis_lock("reblog:#{current_account.id}:#{@reblog.id}") do
      @status = ReblogService.new.call(current_account, @reblog, reblog_params)
    end

    render json: @status, serializer: REST::StatusSerializer, bookmark_flags: {}
  end

  def destroy
    result = Reblogs::Undo.new.call(current_account, params[:status_id])
    original = result.original
    relationships = StatusRelationshipsPresenter.new([result.owned_boost], current_account.id, reblogs_map: { original.id => false }, attributes_map: { original.id => { reblogs_count: result.count } })
    render json: original, serializer: REST::StatusSerializer, relationships: relationships
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  private

  def set_reblog
    @reblog = Status.find(params[:status_id])
    authorize @reblog, :show?
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  def reblog_params
    params.permit(:visibility)
  end
end
