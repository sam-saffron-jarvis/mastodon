# frozen_string_literal: true

class CreateFeaturedTagService < BaseService
  include Payloadable

  def call(account, name_or_tag, raise_error: true)
    raise ArgumentError unless account.local?

    @account = account
    @featured_tag, created = FeaturedTags.find_or_create!(account, name_or_tag)

    return @featured_tag unless created

    ActivityPub::AccountRawDistributionWorker.perform_async(build_json(@featured_tag), @account.id)
    @featured_tag
  rescue Mastodon::Persistence::RecordInvalid => e
    raise if raise_error

    e.record
  end

  private

  def build_json(featured_tag)
    serialize_payload(featured_tag, ActivityPub::AddHashtagSerializer, signer: @account).to_json
  end
end
