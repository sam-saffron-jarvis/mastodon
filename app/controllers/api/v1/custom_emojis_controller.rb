# frozen_string_literal: true

class Api::V1::CustomEmojisController < Api::BaseController
  include Api::NativeWebClientMetadataRead

  # The web emoji loader sends Content-Type: application/json on a bodyless
  # GET. This read-only controller has no model parameters to wrap.
  wrap_parameters false

  prepend_before_action :prepare_cookie_emoji_reads, only: :index

  vary_by '', unless: :disallow_unauthenticated_api_access?

  def index
    cache_even_if_authenticated! unless disallow_unauthenticated_api_access?
    native_web_client_metadata_read(:custom_emojis) { render_native_emojis }
    return if performed?

    render_with_cache(each_serializer: REST::CustomEmojiSerializer) { custom_emojis_for_api }
  end

  private

  def prepare_cookie_emoji_reads
    return unless ENV.fetch('QSQL_COOKIE_EMOJI_DIRECT', '1') == '1'
    return if self_destruct? || limited_federation_mode? || !NativeCookieEmojiSession.request?(request)

    header = request.get_header('HTTP_COOKIE')
    return unless header&.include?('_mastodon_session=') && header.include?('_session_id=')
    return unless HomeTimelineDatabase.status_creation_reader_available?(User)
    return unless cookies.signed['_session_id'].present?

    request.set_header(NativeCookieEmojiSession::KEY, :ready)
  end

  def current_session
    return super unless request.get_header(NativeCookieEmojiSession::KEY) == :owned
    return @current_session if defined?(@current_session)

    typed = NativeCookieEmojiSession.tracking(cookies.signed['_session_id'])
    typed ? @current_session = typed.first : super
  end

  def custom_emojis_for_api
    if request.get_header(NativeCookieEmojiSession::KEY) == :owned && (catalog = NativeCustomEmojis.load(direct: true))
      return catalog
    end

    CustomEmojiCategory.preload(CustomEmoji.listed.to_a)
  end

  def render_native_emojis
    cache_hit = true
    render_with_cache(each_serializer: REST::CustomEmojiSerializer) do
      cache_hit = false
      NativeCustomEmojis.load
    end
    :cache_hit if cache_hit
  end
end
