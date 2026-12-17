# frozen_string_literal: true

class Api::V1::Accounts::FeaturedTagsController < Api::V1::Accounts::BaseController
  respond_to :json

  def index
    set_account
    render json: (@account.unavailable? ? [] : FeaturedTags.for_account(@account)), each_serializer: REST::FeaturedTagSerializer
  end
end
