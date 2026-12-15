# frozen_string_literal: true

class Api::V1::Trends::StatusesController < Api::BaseController
  vary_by 'Authorization, Accept-Language'

  before_action :set_statuses

  after_action :insert_pagination_headers

  def index
    cache_if_unauthenticated!
    render json: @statuses, each_serializer: REST::StatusSerializer
  end

  private

  def enabled?
    Setting.trends
  end

  def set_statuses
    @statuses = if enabled?
                  preload_collection(statuses_from_trends(limit: limit_param(DEFAULT_STATUSES_LIMIT), offset: offset_param), Status)
                else
                  []
                end
  end

  def statuses_from_trends(limit:, offset:)
    Trends.statuses.public_page(limit:, offset:, account: (current_account if user_signed_in?), locale: content_locale)
  end

  def next_path
    api_v1_trends_statuses_url pagination_params(offset: offset_param + limit_param(DEFAULT_STATUSES_LIMIT)) if records_continue?
  end

  def prev_path
    api_v1_trends_statuses_url pagination_params(offset: offset_param - limit_param(DEFAULT_STATUSES_LIMIT)) if offset_param > limit_param(DEFAULT_STATUSES_LIMIT)
  end

  def offset_param
    params[:offset].to_i
  end

  def records_continue?
    @statuses.size == limit_param(DEFAULT_STATUSES_LIMIT)
  end
end
