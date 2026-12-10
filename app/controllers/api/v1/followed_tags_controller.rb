# frozen_string_literal: true

class Api::V1::FollowedTagsController < Api::BaseController
  TAGS_LIMIT = 100

  before_action -> { doorkeeper_authorize! :follow, :read, :'read:follows' }
  before_action :require_user!
  before_action :set_results

  after_action :insert_pagination_headers

  def index
    tags = @tags || @results.map(&:tag)
    relationships = @relationships || TagRelationshipsPresenter.new(tags, current_user.account_id)
    render json: tags, each_serializer: REST::TagSerializer, relationships:
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_followed_tags_auth
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeApiAuth.followed_tags_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_followed_tags_auth = true
    @native_api_auth_lookup = snapshot.lookup
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_followed_tags_auth && @current_user&.account

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def set_results
    if @native_followed_tags_auth && !Tag.current_scope && !Tag.global_current_scope && !Tag.default_scopes?
      typed = HomeTimelineDatabase.read_status_creation(Tag) do |db|
        results = load_results(db:)
        tags = results.map(&:tag)
        # Keep this separate from page selection: an unfollow can commit between the reads.
        [results, tags, TagRelationshipsPresenter.new(tags, current_user.account_id, db:)]
      end
      if typed
        @results, @tags, @relationships = typed
        return
      end
    end

    @results = load_results
  end

  def load_results(db: nil)
    TagFollows.page_for(
      current_account,
      limit: limit_param(TAGS_LIMIT),
      db:,
      **params_slice(:max_id, :since_id, :min_id).to_h.symbolize_keys
    )
  end

  def next_path
    api_v1_followed_tags_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_followed_tags_url pagination_params(since_id: pagination_since_id) unless @results.empty?
  end

  def pagination_collection
    @results
  end

  def records_continue?
    @results.size == limit_param(TAGS_LIMIT)
  end
end
