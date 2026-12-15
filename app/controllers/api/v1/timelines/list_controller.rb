# frozen_string_literal: true

class Api::V1::Timelines::ListController < Api::V1::Timelines::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:lists' }
  before_action :require_user!

  PERMITTED_PARAMS = %i(limit).freeze

  def show
    list = Lists::List.find_owned!(current_user.account_id, params[:id])
    statuses = ListFeed.new(list).get(limit_param(DEFAULT_STATUSES_LIMIT), params[:max_id], params[:since_id], params[:min_id])
    render_typed_statuses(statuses, render_media: !replica_enabled?)
  end

  private

  def next_path
    api_v1_timelines_list_url params[:id], next_path_params
  end

  def prev_path
    api_v1_timelines_list_url params[:id], prev_path_params
  end
end
