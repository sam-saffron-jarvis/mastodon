# frozen_string_literal: true

class Api::V1::MarkersController < Api::BaseController
  include Api::NativePolledRead
  include Api::NativeWriteExperiment

  before_action -> { doorkeeper_authorize! :read, :'read:statuses' }, only: [:index]
  before_action -> { doorkeeper_authorize! :write, :'write:statuses' }, except: [:index]

  before_action :require_user!

  def index
    payload = native_polled_read(:markers, %w(timeline)) { NativePolledRead.markers(current_user, params[:timeline]) }
    return render json: payload if payload

    with_read_replica do
      @markers = current_user.markers.where(timeline: Array(params[:timeline])).index_by(&:timeline)
    end

    render json: serialize_map(@markers)
  end

  def create
    write_params = nil
    @markers = native_write(:marker_update) do
      write_params = resource_params
      NativeMarkerWrite.call(current_user, write_params)
    end
    unless @markers
      Marker.transaction do
        @markers = {}

        (write_params || resource_params).each_pair do |timeline, timeline_params|
          @markers[timeline] = current_user.markers.find_or_create_by(timeline: timeline)
          @markers[timeline].update!(timeline_params)
        end
      end
    end

    render json: serialize_map(@markers)
  rescue ActiveRecord::StaleObjectError
    render json: { error: 'Conflict during update, please try again' }, status: 409
  end

  private

  def serialize_map(map)
    map.transform_values { |value| ActiveModelSerializers::SerializableResource.new(value, serializer: REST::MarkerSerializer) }
  end

  def resource_params
    params.slice(*Marker::TIMELINES).permit(*Marker::TIMELINES.map { |timeline| { timeline.to_sym => [:last_read_id] } })
  end
end
