# frozen_string_literal: true

class Api::V1::ScheduledStatusesController < Api::BaseController
  include Authorization

  before_action -> { doorkeeper_authorize! :read, :'read:statuses' }, except: [:update, :destroy]
  before_action -> { doorkeeper_authorize! :write, :'write:statuses' }, only: [:update, :destroy]

  before_action :require_user!
  before_action :set_status, except: :index

  after_action :insert_pagination_headers, only: :index

  def index
    @statuses = NativeScheduledStatus.page(
      current_account.id,
      limit: limit_param(DEFAULT_STATUSES_LIMIT),
      options: params_slice(:max_id, :since_id, :min_id)
    )

    render json: @statuses, each_serializer: REST::ScheduledStatusSerializer
  end

  def show
    render json: @status, serializer: REST::ScheduledStatusSerializer
  end

  def update
    @status = NativeScheduledStatus.update!(@status, scheduled_status_params)
    render json: @status, serializer: REST::ScheduledStatusSerializer
  end

  def destroy
    NativeScheduledStatus.destroy!(@status)
    render_empty
  end

  private

  def set_status
    @status = NativeScheduledStatus.find_owned!(current_account.id, params[:id])
  end

  def scheduled_status_params
    params.permit(:scheduled_at)
  end

  def next_path
    api_v1_scheduled_statuses_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_scheduled_statuses_url pagination_params(min_id: pagination_since_id) unless @statuses.empty?
  end

  def records_continue?
    @statuses.size == limit_param(DEFAULT_STATUSES_LIMIT)
  end

  def pagination_collection
    @statuses
  end
end
