# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Translation Languages' do
  describe 'GET /api/v1/instance/translation_languages' do
    def translation_response(native: false)
      events = []
      observer = ->(*args) { events << args.last.slice(:endpoint, :path, :reason) }
      ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') do
        get api_v1_instance_translation_languages_path, headers: (native ? { 'X-Qsql-Native' => '1' } : {})
      end

      [[response.status, response.body, response.headers.values_at('Content-Type', 'Cache-Control', 'Vary', 'ETag')], events]
    end
    context 'when no translation service is configured' do
      it 'identifies the static opt-in path without issuing qsql reads', :aggregate_failures do
        stock = translation_response
        candidate, events = translation_response(native: true)

        expect(candidate).to eq(stock.first)
        expect(events).to eq([{ endpoint: :translation_languages, path: :fallback, reason: :translation_unconfigured }])
      end

      it 'returns empty language matrix', :aggregate_failures do
        get api_v1_instance_translation_languages_path

        expect(response)
          .to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')

        expect(response.parsed_body)
          .to eq({})
      end
    end

    context 'when a translation service is configured' do
      before { configure_translation_service }

      it 'returns language matrix', :aggregate_failures do
        get api_v1_instance_translation_languages_path

        expect(response)
          .to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')

        expect(response.parsed_body)
          .to match({ und: %w(en de), en: ['de'] })
      end

      it 'identifies provider and cache reads and preserves the stock JSON and response headers', :aggregate_failures do
        stock, = translation_response
        Rails.cache.delete('translation_service/languages')

        candidate, provider_events = translation_response(native: true)
        cached, cache_events = translation_response(native: true)

        expect(candidate).to eq(stock)
        expect(cached).to eq(stock)
        expect(provider_events).to eq([{ endpoint: :translation_languages, path: :fallback, reason: :translation_provider }])
        expect(cache_events).to eq([{ endpoint: :translation_languages, path: :fallback, reason: :translation_cache_hit }])
      end

      private

      def configure_translation_service
        allow(TranslationService).to receive_messages(configured?: true, configured: service_double)
      end

      def service_double
        instance_double(TranslationService::DeepL, languages: { nil => %w(en de), 'en' => ['de'] })
      end
    end
  end
end
