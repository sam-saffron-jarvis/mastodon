# frozen_string_literal: true

class Api::V1::BookmarksController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:bookmarks' }
  before_action :require_user!
  after_action :insert_pagination_headers

  def index
    statuses = results.map(&:status)
    HomeStatusPage.preload(statuses, render_media: true)
    HomeStatusPage.preload_quote_targets(statuses)
    relationships = StatusRelationshipsPresenter.new(statuses, current_account.id, batch_flags: true)
    HomeStatusPage.preload_render_quote_accounts(statuses, render_media: true)
    render json: statuses, each_serializer: REST::StatusSerializer, relationships:, home_status_page: true,
           home_render_media: true, home_render_reads: HomeStatusRenderReads::Page.new
  end

  private

  def results
    @results ||= BookmarkRepository.page(current_account.id, limit_param(DEFAULT_STATUSES_LIMIT), params_slice(:max_id, :since_id, :min_id))
  end

  def next_path
    api_v1_bookmarks_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_bookmarks_url pagination_params(min_id: pagination_since_id) unless results.empty?
  end

  def pagination_collection
    results
  end

  def records_continue?
    results.size == limit_param(DEFAULT_STATUSES_LIMIT)
  end
end
