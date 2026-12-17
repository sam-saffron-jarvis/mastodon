# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'API V1 Announcements Reactions' do
  let(:user)   { Fabricate(:user) }
  let(:scopes) { 'write:favourites' }
  let(:token)  { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: scopes) }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  let!(:announcement) { Fabricate(:announcement) }

  def reaction_rows
    ActiveRecord::Base.connection.select_all(
      'SELECT account_id, announcement_id, name FROM announcement_reactions'
    ).to_a
  end

  describe 'PUT /api/v1/announcements/:announcement_id/reactions/:id' do
    context 'without token' do
      it 'returns http unauthorized' do
        put "/api/v1/announcements/#{announcement.id}/reactions/#{escaped_emoji}"

        expect(response).to have_http_status(401)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'with token' do
      before do
        put "/api/v1/announcements/#{announcement.id}/reactions/#{escaped_emoji}", headers: headers
      end

      it 'creates reaction', :aggregate_failures do
        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(reaction_rows).to contain_exactly(
          hash_including('account_id' => user.account_id, 'announcement_id' => announcement.id, 'name' => '😂')
        )
      end
    end
  end

  describe 'DELETE /api/v1/announcements/:announcement_id/reactions/:id' do
    before do
      AnnouncementReactions.create!(account_id: user.account.id, announcement_id: announcement.id, name: '😂')
    end

    context 'without token' do
      it 'returns http unauthorized' do
        delete "/api/v1/announcements/#{announcement.id}/reactions/#{escaped_emoji}"
        expect(response).to have_http_status(401)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'with token' do
      before do
        delete "/api/v1/announcements/#{announcement.id}/reactions/#{escaped_emoji}", headers: headers
      end

      it 'deletes the reaction', :aggregate_failures do
        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(reaction_rows).to be_empty
      end
    end
  end

  describe 'DELETE when the authenticated viewer has no matching reaction' do
    it 'returns the stock 404 without touching a different account, announcement, or name', :aggregate_failures do
      Fabricate(:announcement_reaction, announcement:, name: '😂')
      Fabricate(:announcement_reaction, account: user.account, name: '😂')
      Fabricate(:announcement_reaction, account: user.account, announcement:, name: '❤️')
      before_rows = reaction_rows

      expect { delete "/api/v1/announcements/#{announcement.id}/reactions/#{escaped_emoji}", headers: headers }
        .to not_change(PublishAnnouncementReactionWorker.jobs, :size)

      expect(response).to have_http_status(404)
      expect(response.body).to eq('{"error":"Record not found"}')
      expect(reaction_rows).to match_array(before_rows)
    end
  end

  def escaped_emoji
    CGI.escape('😂')
  end
end
