# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'API V1 Announcements' do
  include_context 'with API authentication', oauth_scopes: 'read'

  let!(:announcement) { Fabricate(:announcement) }

  describe 'GET /api/v1/announcements' do
    context 'without token' do
      it 'returns http unprocessable entity' do
        get '/api/v1/announcements'

        expect(response).to have_http_status(422)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    it 'queries the grouped reactions once while serializing the list', :aggregate_failures do
      Fabricate(:announcement_reaction, account: user.account, announcement: announcement, name: '👍')
      calls = []
      listener = Qsql.subscribe { |event| calls << event.label if event.label.to_s == 'AnnouncementReactionQueries::GroupedCountsForAccount' }

      get '/api/v1/announcements', headers: headers

      expect(response).to have_http_status(200)
      expect(response.parsed_body.sole.fetch('reactions')).to eq([{ 'name' => '👍', 'count' => 1, 'me' => true }])
      expect(calls.size).to eq(1)
    ensure
      Qsql.unsubscribe(listener) if listener
    end

    context 'with token' do
      before do
        get '/api/v1/announcements', headers: headers
      end

      it 'returns http success' do
        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end
  end

  describe 'POST /api/v1/announcements/:id/dismiss' do
    context 'without token' do
      it 'returns http unauthorized' do
        post "/api/v1/announcements/#{announcement.id}/dismiss"

        expect(response).to have_http_status(401)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'with token' do
      let(:scopes) { 'write:accounts' }

      before do
        post "/api/v1/announcements/#{announcement.id}/dismiss", headers: headers
      end

      it 'dismisses announcement', :aggregate_failures do
        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        # The retired model owned the only association; assert the committed row.
        rows = ActiveRecord::Base.connection.select_all('SELECT account_id, announcement_id FROM announcement_mutes').to_a
        expect(rows).to eq([{ 'account_id' => user.account_id, 'announcement_id' => announcement.id }])
      end
    end
  end
end
