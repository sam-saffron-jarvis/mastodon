# frozen_string_literal: true

class Api::V1::FeaturedTags::SuggestionsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:accounts' }, only: :index
  before_action :require_user!
  before_action :set_recently_used_tags, only: :index

  RECENT_TAGS_LIMIT = 10

  def index
    render json: @recently_used_tags, each_serializer: REST::TagSerializer, relationships: TagRelationshipsPresenter.new(@recently_used_tags, current_user&.account_id)
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_featured_tag_suggestions_auth
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeApiAuth.featured_tag_suggestions_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_featured_tag_suggestions_auth = true
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_featured_tag_suggestions_auth && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def set_recently_used_tags
    @recently_used_tags = Tag.suggestions_for_account(current_account, limit: RECENT_TAGS_LIMIT)
  end
end
