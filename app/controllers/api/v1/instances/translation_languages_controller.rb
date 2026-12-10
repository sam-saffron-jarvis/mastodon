# frozen_string_literal: true

class Api::V1::Instances::TranslationLanguagesController < Api::V1::Instances::BaseController
  before_action :set_languages

  def show
    cache_even_if_authenticated!
    render json: @languages
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_translation_bearer
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeApiAuth.translation_languages_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info, preserve_cached_rows: true)
    return super unless snapshot

    @native_translation_bearer = true
    @doorkeeper_token = snapshot.lookup.token
  end

  def find_bearer_owner(token)
    return super unless @native_translation_bearer && !limited_federation_mode?

    NativeSuggestionsAuth.owner(token.resource_owner_id) || super
  end

  def track_access_token_last_use(token)
    return super unless @native_translation_bearer && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def set_languages
    return load_languages unless request.headers['X-Qsql-Native'] == '1'

    ActiveSupport::Notifications.instrument('native.web_client_read', endpoint: :translation_languages, path: :fallback) do |event|
      event[:reason] = load_languages
    end
  end

  def load_languages
    unless TranslationService.configured?
      @languages = {}
      return :translation_unconfigured
    end

    reason = :translation_cache_hit
    @languages = Rails.cache.fetch('translation_service/languages', expires_in: 7.days, race_condition_ttl: 1.hour) do
      reason = :translation_provider
      TranslationService.configured.languages
    end
    @languages['und'] = @languages.delete(nil) if @languages.key?(nil)
    reason
  end
end
