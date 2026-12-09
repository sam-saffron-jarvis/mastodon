# frozen_string_literal: true

class RemoveFeaturedTagService < BaseService
  include Payloadable

  def call(account, featured_tag_or_tag)
    raise ArgumentError unless account.local?

    @account = account
    @featured_tag = FeaturedTags.find_for(account, featured_tag_or_tag)
    return if @featured_tag.nil?

    FeaturedTags.destroy!(@featured_tag)

    ActivityPub::AccountRawDistributionWorker.perform_async(build_json(@featured_tag), account.id) if @account.local?
  end

  private

  def build_json(featured_tag)
    serialize_payload(featured_tag, ActivityPub::RemoveHashtagSerializer, signer: @account).to_json
  end
end
