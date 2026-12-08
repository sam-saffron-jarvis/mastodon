# frozen_string_literal: true

class Api::V1::CustomEmojisController < Api::BaseController
  include Api::NativeWebClientMetadataRead

  # The web emoji loader sends Content-Type: application/json on a bodyless
  # GET. This read-only controller has no model parameters to wrap.
  wrap_parameters false

  vary_by '', unless: :disallow_unauthenticated_api_access?

  def index
    cache_even_if_authenticated! unless disallow_unauthenticated_api_access?
    native_web_client_metadata_read(:custom_emojis) { render_native_emojis }
    return if performed?

    render_with_cache(each_serializer: REST::CustomEmojiSerializer) { CustomEmoji.listed.includes(:category) }
  end

  private

  def render_native_emojis
    cache_hit = true
    render_with_cache(each_serializer: REST::CustomEmojiSerializer) do
      cache_hit = false
      NativeCustomEmojis.load
    end
    :cache_hit if cache_hit
  end
end
