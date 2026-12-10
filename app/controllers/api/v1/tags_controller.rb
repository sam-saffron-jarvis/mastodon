# frozen_string_literal: true

class Api::V1::TagsController < Api::BaseController
  include Api::NativeWebClientMetadataRead

  before_action -> { doorkeeper_authorize! :follow, :write, :'write:follows' }, only: [:follow, :unfollow]
  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, only: [:feature, :unfeature]
  before_action :require_user!, except: :show
  before_action :set_or_create_tag, except: :show

  override_rate_limit_headers :follow, family: :follows

  def show
    return if native_web_client_metadata_read(:tag_show, %w(id)) { render_native_tag }

    if @native_tag_show_auth && NativeTagShow.direct_connection? && (result = NativeTagShow.load(params[:id], current_user&.account_id, direct: true))
      cache_if_unauthenticated!
      return render json: result.tag, serializer: REST::TagSerializer, relationships: result.relationships
    end

    set_or_create_tag
    return if performed?

    cache_if_unauthenticated!
    render json: @tag, serializer: REST::TagSerializer
  end

  def follow
    TagFollows.find_or_create!(account: current_account, tag: @tag, rate_limit: true)
    render json: @tag, serializer: REST::TagSerializer
  end

  def unfollow
    TagFollows.delete_for(current_account, @tag)
    TagUnmergeWorker.perform_async(@tag.id, current_account.id)
    render json: @tag, serializer: REST::TagSerializer
  end

  def feature
    CreateFeaturedTagService.new.call(current_account, @tag)
    render json: @tag, serializer: REST::TagSerializer
  end

  def unfeature
    RemoveFeaturedTagService.new.call(current_account, @tag)
    render json: @tag, serializer: REST::TagSerializer
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_tag_show_auth
    return super unless action_name == 'show' && !defined?(@doorkeeper_token) && NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeApiAuth.tag_show_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info, preserve_cached_rows: true)
    return super unless snapshot

    @native_tag_show_auth = true
    @doorkeeper_token = snapshot.lookup.token
  end

  def find_bearer_owner(token)
    return super unless @native_tag_show_auth && !limited_federation_mode?

    NativeSuggestionsAuth.owner(token.resource_owner_id) || super
  end

  def track_access_token_last_use(token)
    return super unless @native_tag_show_auth && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def render_native_tag
    id = params[:id]
    return :invalid_tag unless id.is_a?(String) && Tag::HASHTAG_NAME_RE.match?(id)

    result = NativeTagShow.load(id, current_user&.account_id)
    cache_if_unauthenticated!
    render json: result.tag, serializer: REST::TagSerializer, relationships: result.relationships
    nil
  end

  def set_or_create_tag
    return not_found unless Tag::HASHTAG_NAME_RE.match?(params[:id])

    @tag = Tag.find_normalized(params[:id]) || Tag.new(name: params[:id], display_name: params[:id])
  end
end
