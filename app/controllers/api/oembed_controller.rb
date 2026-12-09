# frozen_string_literal: true

class Api::OEmbedController < Api::BaseController
  STATUS_ID = ActiveModel::Type::Integer.new(limit: 8)
  private_constant :STATUS_ID

  skip_before_action :require_authenticated_user!

  before_action :set_status
  before_action :require_public_status!

  def show
    render json: @status, serializer: OEmbedSerializer, root: 'status', width: params[:maxwidth], height: params[:maxheight]
  end

  private

  def set_status
    url = params[:url]
    route = recognize_permalink(url)
    return not_found unless route
    return status_not_found unless route[:action] == 'show' && TagManager.instance.local_url?(url) && route[:controller] == 'statuses'

    id = status_id(route[:id])
    @status = Qsql.source.with(connection_owner: ApplicationRecord) { |db| OEmbedStatusQueries::Find.call(db, id:) } if id
    status_not_found unless @status
  end

  def recognize_permalink(url)
    Rails.application.routes.recognize_path(url)
  rescue ActionController::RoutingError
    nil
  end

  # Keep the API's lookup-miss body distinct from an existing hidden status.
  def status_not_found
    render json: { error: 'Record not found' }, status: 404
  end

  def require_public_status!
    not_found if @status.hidden?
  end

  def status_id(id)
    STATUS_ID.serialize(id)
  rescue ActiveModel::RangeError
    nil
  end
end
