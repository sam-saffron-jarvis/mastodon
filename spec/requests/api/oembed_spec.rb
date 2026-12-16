# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'API OEmbed' do
  describe 'GET /api/oembed' do
    before { host! Rails.configuration.x.local_domain }

    context 'when status is public' do
      let(:status) { Fabricate(:status, visibility: :public) }

      it 'returns success with private cache control headers' do
        get '/api/oembed', params: { url: short_account_status_url(status.account, status) }

        expect(response)
          .to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.headers['Cache-Control'])
          .to include('private, no-store')
      end
    end

    context 'with an unlisted status' do
      let(:status) { Fabricate(:status, visibility: :unlisted) }

      it 'uses the resolved status and author even when the permalink username differs' do
        url = short_account_status_url(account_username: 'different-author', id: "#{status.id}suffix")
        get '/api/oembed', params: { url: url, maxwidth: '312px', maxheight: '450' }

        expect(response).to have_http_status(200)
        expect(response.parsed_body).to include('author_url' => short_account_url(status.account), 'width' => 312, 'height' => 450)
        expect(response.parsed_body.fetch('html')).to include(embed_short_account_status_url(status.account, status))
      end

      it 'does not look up the target for a non-local permalink' do
        url = short_account_status_url(status.account, status, host: 'example.org')
        get '/api/oembed', params: { url: url }

        expect(response).to have_http_status(404)
        expect(response.parsed_body).to eq('error' => 'Record not found')
      end

      it 'keeps the lookup-miss body for a discarded status' do
        StatusFixture.write_row(status, deleted_at: Time.current)
        get '/api/oembed', params: { url: short_account_status_url(status.account, status) }

        expect(response).to have_http_status(404)
        expect(response.parsed_body).to eq('error' => 'Record not found')
      end
    end

    context 'when status is not public' do
      let(:status) { Fabricate(:status, visibility: :direct) }

      it 'returns not found' do
        get '/api/oembed', params: { url: short_account_status_url(status.account, status) }

        expect(response)
          .to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body).to eq('error' => 'Not Found')
      end
    end
  end
end
