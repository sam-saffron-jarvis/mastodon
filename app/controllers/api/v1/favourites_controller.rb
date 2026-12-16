# frozen_string_literal: true

class Api::V1::FavouritesController < Api::BaseController
  include Api::RequestTokenSnapshot

  before_action -> { doorkeeper_authorize! :read, :'read:favourites' }
  before_action :require_user!
  after_action :insert_pagination_headers

  def index
    @limit = limit_param(DEFAULT_STATUSES_LIMIT)
    @favourites = SavedPosts.favourites(current_account.id, @limit, params_slice(:max_id, :since_id, :min_id))
    render json: REST::Timeline.saved_posts(@favourites, current_user)
  end

  private

  def request_snapshot_allowed?
    NativeApiAuth.favourites_index_request?(request)
  end

  def pagination_collection
    @favourites
  end

  def next_path
    api_v1_favourites_url pagination_params(max_id: pagination_max_id) if @favourites.size == @limit
  end

  def prev_path
    api_v1_favourites_url pagination_params(min_id: pagination_since_id) if @favourites.any?
  end
end
