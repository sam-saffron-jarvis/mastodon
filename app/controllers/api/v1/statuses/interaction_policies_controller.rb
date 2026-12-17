# frozen_string_literal: true

class Api::V1::Statuses::InteractionPoliciesController < Api::V1::Statuses::BaseController
  include Api::InteractionPoliciesConcern

  before_action -> { doorkeeper_authorize! :write, :'write:statuses' }

  def update
    authorize @status, :update?

    Posting::Edit.change_quote_policy!(@status, quote_approval_policy)

    render json: @status, serializer: REST::StatusSerializer
  end

  private

  def status_params
    params.permit(:quote_approval_policy)
  end
end
