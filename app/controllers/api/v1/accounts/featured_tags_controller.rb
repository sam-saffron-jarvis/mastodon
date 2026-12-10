# frozen_string_literal: true

class Api::V1::Accounts::FeaturedTagsController < Api::V1::Accounts::BaseController
  respond_to :json

  def index
    if @native_featured_tags_auth && NativeAccountFeaturedTags.direct_connection? &&
       (tags = NativeAccountFeaturedTags.load(params[:account_id].to_i))
      return render json: tags, each_serializer: REST::FeaturedTagSerializer
    end

    set_account
    render json: (@account.unavailable? ? [] : FeaturedTags.for_account(@account)), each_serializer: REST::FeaturedTagSerializer
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_featured_tags_auth
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeAccountFeaturedTags.direct_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info, preserve_cached_rows: true)
    return super unless snapshot

    @native_featured_tags_auth = true
    @doorkeeper_token = snapshot.lookup.token
  end

  def find_bearer_owner(token)
    return super unless @native_featured_tags_auth && !limited_federation_mode?

    NativeSuggestionsAuth.owner(token.resource_owner_id) || super
  end

  def track_access_token_last_use(token)
    return super unless @native_featured_tags_auth && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end
end
