# frozen_string_literal: true

class Api::V1::Accounts::FeaturedTagsController < Api::V1::Accounts::BaseController
  include Api::NativeWebClientMetadataRead

  respond_to :json

  def index
    return if native_web_client_metadata_read(:account_featured_tags, %w(account_id)) { render_native_featured_tags }

    set_account
    render json: (@account.unavailable? ? [] : FeaturedTags.for_account(@account)), each_serializer: REST::FeaturedTagSerializer
  end

  private

  def render_native_featured_tags
    id = params[:account_id]
    return :unsupported_account_id unless id.is_a?(String) && id.match?(/\A[1-9]\d{0,18}\z/) && id.to_i < 2**63

    featured_tags = NativeAccountFeaturedTags.load(id.to_i)
    return featured_tags if featured_tags.is_a?(Symbol)

    render json: featured_tags, each_serializer: REST::FeaturedTagSerializer
    nil
  end
end
