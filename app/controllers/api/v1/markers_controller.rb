# frozen_string_literal: true

class Api::V1::MarkersController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:statuses' }, only: [:index]
  before_action -> { doorkeeper_authorize! :write, :'write:statuses' }, except: [:index]

  before_action :require_user!

  def index
    markers = with_read_replica do
      NativeMarker.index(current_user, Array(params[:timeline]))
    end

    render json: serialize_map(markers)
  end

  def create
    render json: serialize_map(NativeMarker.update(current_user, resource_params))
  rescue Mastodon::Persistence::StaleObjectError
    render json: { error: 'Conflict during update, please try again' }, status: 409
  end

  private

  def serialize_map(map)
    map.transform_values { |value| ActiveModelSerializers::SerializableResource.new(value, serializer: REST::MarkerSerializer) }
  end

  def resource_params
    params.slice(*NativeMarker::TIMELINES).permit(*NativeMarker::TIMELINES.map { |timeline| { timeline.to_sym => [:last_read_id] } })
  end
end
