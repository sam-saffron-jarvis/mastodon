# frozen_string_literal: true

class Api::V1::Statuses::HistoriesController < Api::V1::Statuses::BaseController
  include Api::StatusDetailAuth

  before_action -> { authorize_if_got_token! :read, :'read:statuses' }

  def show
    cache_if_unauthenticated!
    render json: status_edits, each_serializer: REST::StatusEditSerializer
  end

  private

  def status_edits
    edits = @status.edits.to_a
    edits = edits.each { |edit| edit.preload_status(@status) }
    edits.presence || [Posting::History.capture(@status, at_time: @status.edited_at || @status.created_at)]
  end
end
