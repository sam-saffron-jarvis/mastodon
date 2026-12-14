# frozen_string_literal: true

class Api::V1::MarkersController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:statuses' }, only: [:index]
  before_action -> { doorkeeper_authorize! :write, :'write:statuses' }, except: [:index]

  before_action :require_user!

  def index
    markers = with_read_replica do
      NativeMarker.index(current_user, Array(params[:timeline]), direct: @native_marker_index_auth)
    end

    render json: serialize_map(markers)
  end

  def create
    render json: serialize_map(NativeMarker.update(current_user, resource_params))
  rescue Mastodon::Persistence::StaleObjectError
    render json: { error: 'Conflict during update, please try again' }, status: 409
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_marker_index_auth
    return super unless action_name == 'index' && !defined?(@doorkeeper_token) && NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeApiAuth.notifications_marker_request?(request) && (request.path_parameters.keys - %i(controller action)).empty?

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_marker_index_auth = true
    @native_api_auth_lookup = snapshot.lookup
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_marker_index_auth && @current_user&.account

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def serialize_map(map)
    map.transform_values { |value| ActiveModelSerializers::SerializableResource.new(value, serializer: REST::MarkerSerializer) }
  end

  def resource_params
    params.slice(*NativeMarker::TIMELINES).permit(*NativeMarker::TIMELINES.map { |timeline| { timeline.to_sym => [:last_read_id] } })
  end
end
