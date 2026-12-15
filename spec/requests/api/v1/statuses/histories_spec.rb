# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'API V1 Statuses Histories' do
  let(:user)  { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: scopes) }
  let(:scopes)  { 'read:statuses' }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  context 'with persisted status revisions' do
    let(:status) { Fabricate(:status, account: user.account, text: 'First text', visibility: :private) }
    let(:scopes) { 'read:statuses write:statuses' }

    it 'serves prior text and preserved media descriptions in revision order', :aggregate_failures do
      media = Fabricate(:media_attachment, account: user.account, description: 'Original description')
      status.media_attachments << media
      path = "/api/v1/statuses/#{status.id}"

      put path, headers: headers, params: {
        status: 'Updated text', media_ids: [media.id.to_s],
        media_attributes: [{ id: media.id, description: 'Edited description' }],
      }
      expect(response).to have_http_status(:ok)

      get "#{path}/history", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to match([
        include(content: '<p>First text</p>', media_attachments: [include(id: media.id.to_s, description: 'Original description')]),
        include(content: '<p>Updated text</p>', media_attachments: [include(id: media.id.to_s, description: 'Edited description')]),
      ])
      expect(response.headers['Cache-Control']).not_to include('public')
    end

    it 'does not expose private revisions to another viewer or a deleted history to its owner', :aggregate_failures do
      status
      UpdateStatusService.new.call(status, user.account_id, text: 'Revised text')
      path = "/api/v1/statuses/#{status.id}/history"
      other = Fabricate(:accessible_access_token, resource_owner_id: Fabricate(:user).id, scopes: 'read:statuses')

      get path, headers: { 'Authorization' => "Bearer #{other.token}" }
      expect(response).to have_http_status(:not_found)

      Posting::Delete.call(status, redraft: true)
      get path, headers: headers
      expect(response).to have_http_status(:not_found)
    end
  end

  context 'with an oauth token' do
    describe 'GET /api/v1/statuses/:status_id/history' do
      let(:status) { Fabricate(:status, account: user.account) }

      before do
        get "/api/v1/statuses/#{status.id}/history", headers: headers
      end

      it 'returns http success' do
        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body.size).to_not be 0
      end
    end
  end
end
