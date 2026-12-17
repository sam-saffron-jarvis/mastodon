# frozen_string_literal: true

class Api::V1::BookmarksController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:bookmarks' }
  before_action :require_user!
  after_action :insert_pagination_headers

  def index
    @limit = limit_param(DEFAULT_STATUSES_LIMIT)
    @bookmarks = SavedPosts.bookmarks(current_account.id, @limit, params_slice(:max_id, :since_id, :min_id))
    render json: REST::Timeline.saved_posts(@bookmarks, current_user)
  end

  private

  def pagination_collection
    @bookmarks
  end

  def next_path
    api_v1_bookmarks_url pagination_params(max_id: pagination_max_id) if @bookmarks.size == @limit
  end

  def prev_path
    api_v1_bookmarks_url pagination_params(min_id: pagination_since_id) if @bookmarks.any?
  end
end
