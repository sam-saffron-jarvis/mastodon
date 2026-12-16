# frozen_string_literal: true

class Api::V1::BookmarksController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:bookmarks' }
  before_action :require_user!
  after_action :insert_pagination_headers

  def index
    @limit = limit_param(DEFAULT_STATUSES_LIMIT)
    @bookmarks = Bookmarks::Page.load(current_account.id, @limit, params_slice(:max_id, :since_id, :min_id))
    posts = HomeStatusPage.project(@bookmarks.map(&:status), render_media: true)
    HomeStatusPage.preload_quote_targets(posts)
    relationships = StatusRelationshipsPresenter.new(posts, current_account.id, batch_flags: true)
    HomeStatusPage.preload_render_quote_accounts(posts, render_media: true)
    render json: REST::Timeline.render_posts(posts, current_user, relationships)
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
