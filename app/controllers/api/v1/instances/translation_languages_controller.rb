# frozen_string_literal: true

class Api::V1::Instances::TranslationLanguagesController < Api::V1::Instances::BaseController
  before_action :set_languages

  def show
    cache_even_if_authenticated!
    render json: @languages
  end

  private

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
