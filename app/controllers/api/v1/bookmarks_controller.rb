# frozen_string_literal: true

class Api::V1::BookmarksController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:bookmarks' }
  before_action :require_user!
  after_action :insert_pagination_headers

  def index
    if @bookmark_page_snapshot && NativeBookmarkPage.connection? && (page = NativeBookmarkPage.load(current_account.id, DEFAULT_STATUSES_LIMIT))
      @results = page
      return render json: [] if page.empty?
      # Raw bookmarks pointing at boosts are legal legacy rows. Reuse the
      # already selected page but keep their stock association/presenter reads.
      if page.any? { |bookmark| bookmark.status.reblog? }
        return Status.with_connection(prevent_permanent_checkout: true) { render_stock_bookmark_page }
      end

      return render_native_bookmark_page
    end

    render_stock_bookmark_page
  end

  private

  def render_stock_bookmark_page
    @statuses = load_statuses
    render json: @statuses, each_serializer: REST::StatusSerializer, relationships: StatusRelationshipsPresenter.new(@statuses, current_user&.account_id)
  end

  def render_native_bookmark_page
    @statuses = HomeStatusPage.preload(@results.map(&:status), render_media: true)
    HomeStatusPage.preload_quote_targets(@statuses)
    relationships = StatusRelationshipsPresenter.new(@statuses, current_user.account_id, batch_flags: true)
    HomeStatusPage.preload_render_quote_accounts(@statuses, render_media: true)
    @statuses.each { |status| NativeBookmarkPage.install_default_stat(status.account) }
    render json: @statuses, each_serializer: REST::StatusSerializer, relationships:, home_status_page: true,
           home_render_media: true, home_render_reads: HomeStatusRenderReads
  end

  def doorkeeper_token
    return @doorkeeper_token if @bookmark_page_snapshot
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeBookmarkPage.request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    # Claim the stock-order token, including a cached miss, at the first
    # controller read. Later cache invalidations must not replace that token.
    @bookmark_page_snapshot = true
    @native_api_auth_lookup = snapshot.lookup
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @bookmark_page_snapshot && @current_user&.account

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def load_statuses
    preloaded_bookmarks
  end

  def preloaded_bookmarks
    preload_collection(results.map(&:status), Status)
  end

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
