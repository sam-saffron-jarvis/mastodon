# frozen_string_literal: true

class Api::V1::Statuses::SourcesController < Api::V1::Statuses::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:statuses' }

  def show
    render json: @status, serializer: REST::StatusSourceSerializer
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_status_source_auth
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeApiAuth.status_source_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_status_source_auth = true
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_status_source_auth && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end
end
