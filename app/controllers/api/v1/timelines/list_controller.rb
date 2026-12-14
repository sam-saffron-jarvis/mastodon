# frozen_string_literal: true

class Api::V1::Timelines::ListController < Api::V1::Timelines::BaseController
  include Api::NativeStatusRead

  before_action -> { doorkeeper_authorize! :read, :'read:lists' }
  before_action :require_user!

  PERMITTED_PARAMS = %i(limit).freeze

  def show
    page = native_status_read(:list, %w(id)) do |feed|
      list_id = native_status_read_id
      feed if list_id && feed.list(list_id)
    end
    if page
      @statuses = page.statuses
      return render json: page.json
    end

    set_list
    set_statuses
    render json: @statuses,
           each_serializer: REST::StatusSerializer,
           relationships: StatusRelationshipsPresenter.new(@statuses, current_user.account_id)
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_list_timeline_id
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)

    id = NativeListTimeline.request_id(request)
    return super unless id

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_list_timeline_id = id
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_list_timeline_id && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def set_list
    account_id = current_user.account_id
    if @native_list_timeline_id
      owner_lookup = HomeTimelineDatabase.read_status_creation(ApplicationRecord) do |db|
        [ListQueries::OwnedById.call(db, account_id:, id: @native_list_timeline_id)]
      end
      if owner_lookup
        @list = Lists::List.from_row(owner_lookup.first) || raise(Mastodon::Persistence::RecordNotFound)
        return
      end
    end

    @list = Lists::List.find_owned!(account_id, params[:id])
  end

  def set_statuses
    @statuses = preloaded_list_statuses
  end

  def preloaded_list_statuses
    preload_collection list_statuses, Status
  end

  def list_statuses
    list_feed.get(
      limit_param(DEFAULT_STATUSES_LIMIT),
      params[:max_id],
      params[:since_id],
      params[:min_id]
    )
  end

  def list_feed
    ListFeed.new(@list)
  end

  def next_path
    api_v1_timelines_list_url params[:id], next_path_params
  end

  def prev_path
    api_v1_timelines_list_url params[:id], prev_path_params
  end
end
