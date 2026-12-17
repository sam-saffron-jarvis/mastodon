# frozen_string_literal: true

class Api::V1::Admin::Trends::StatusesController < Api::V1::Trends::StatusesController
  include Authorization
  include Admin::PermissionsConcern

  before_action -> { authorize_if_got_token! :'admin:read' }, only: :index
  before_action -> { authorize_if_got_token! :'admin:write' }, except: :index

  after_action :verify_authorized, except: :index

  def index
    if current_user&.can?(:manage_taxonomies)
      render json: @statuses, each_serializer: REST::Admin::Trends::StatusSerializer
    else
      super
    end
  end

  def approve
    authorize [:admin, :status], :review?

    status = Status.find(params[:id])
    TrendReview.set_status_trendable(status, true)
    render json: status, serializer: REST::Admin::Trends::StatusSerializer
  end

  def reject
    authorize [:admin, :status], :review?

    status = Status.find(params[:id])
    TrendReview.set_status_trendable(status, false)
    render json: status, serializer: REST::Admin::Trends::StatusSerializer
  end

  private

  def enabled?
    super || current_user&.can?(:manage_taxonomies)
  end

  def statuses_from_trends(limit:, offset:)
    if current_user&.can?(:manage_taxonomies)
      Trends.statuses.moderation_page(limit:, offset:)
    else
      super
    end
  end
end
