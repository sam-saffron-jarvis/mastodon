# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'API V1 Statuses Contexts' do
  describe 'GET /api/v1/statuses/:status_id/context' do
    context 'with an oauth token' do
      let(:user) { Fabricate(:user) }
      let(:client_app) { Fabricate(:application, name: 'Test app', website: 'http://testapp.com') }
      let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, application: client_app, scopes: scopes) }
      let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

      let(:scopes) { 'read:statuses' }

      it 'still filters a blocked quote in the ancestor of a leaf', :aggregate_failures do
        quote = Fabricate(:quote, state: :accepted)
        leaf = Fabricate(:status, account: user.account, thread: quote.status)
        user.account.block!(quote.quoted_account)

        get "/api/v1/statuses/#{leaf.id}/context", headers: headers

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body[:descendants]).to be_empty
        expect(response.parsed_body[:ancestors].sole[:quote]).to include(state: 'blocked_account')
      end

      context 'with a public status' do
        let(:status) { Fabricate(:status, account: user.account) }

        before { Fabricate(:status, account: user.account, thread: status) }

        it 'returns http success' do
          get "/api/v1/statuses/#{status.id}/context", headers: headers

          expect(response)
            .to have_http_status(200)
          expect(response.media_type)
            .to eq('application/json')
          expect(response.parsed_body)
            .to include(ancestors: be_an(Array).and(be_empty))
            .and include(descendants: be_an(Array).and(be_present))
        end
      end

      context 'with a public status that is a reply' do
        let(:status) { Fabricate(:status, account: user.account, thread: Fabricate(:status)) }

        before { Fabricate(:status, account: user.account, thread: status) }

        it 'walks both tree directions with typed IDs and keeps stock visibility', :aggregate_failures do
          hidden = Fabricate(:status, thread: status, visibility: :private)
          kept = Fabricate(:status, thread: hidden)
          events = capture_notifications('sql.qsql') { get "/api/v1/statuses/#{status.id}/context", headers: headers }

          expect(response).to have_http_status(:ok)
          expect(events.map { |event| event.payload[:label] }).to include('NativeStatusContextQueries::Ancestors', 'NativeStatusContextQueries::Descendants')
          expect(response.parsed_body[:ancestors].pluck(:id)).to eq([status.in_reply_to_id.to_s])
          descendants = response.parsed_body[:descendants].pluck(:id)
          expect(descendants).to include(kept.id.to_s)
          expect(descendants).not_to include(hidden.id.to_s)
        end

        it 'returns http success' do
          get "/api/v1/statuses/#{status.id}/context", headers: headers

          expect(response)
            .to have_http_status(200)
          expect(response.media_type)
            .to eq('application/json')
          expect(response.parsed_body)
            .to include(ancestors: be_an(Array).and(be_present))
            .and include(descendants: be_an(Array).and(be_present))
        end
      end
    end

    context 'without an oauth token' do
      context 'with a public status' do
        let(:status) { Fabricate(:status, visibility: :public) }

        before { Fabricate(:status, thread: status) }

        it 'returns http success' do
          get "/api/v1/statuses/#{status.id}/context"

          expect(response)
            .to have_http_status(200)
          expect(response.media_type)
            .to eq('application/json')
          expect(response.parsed_body)
            .to include(ancestors: be_an(Array).and(be_empty))
            .and include(descendants: be_an(Array).and(be_present))
        end
      end

      context 'with a public status that is a reply' do
        let(:status) { Fabricate(:status, visibility: :public, thread: Fabricate(:status)) }

        before { Fabricate(:status, thread: status) }

        it 'returns http success' do
          get "/api/v1/statuses/#{status.id}/context"

          expect(response)
            .to have_http_status(200)
          expect(response.media_type)
            .to eq('application/json')
          expect(response.parsed_body)
            .to include(ancestors: be_an(Array).and(be_present))
            .and include(descendants: be_an(Array).and(be_present))
        end
      end
    end
  end
end
