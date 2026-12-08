# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'API V1 Statuses Mutes' do
  let(:user)  { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: scopes) }
  let(:scopes)  { 'write:mutes' }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  context 'with an oauth token' do
    describe 'POST /api/v1/statuses/:status_id/mute' do
      let(:status) { Fabricate(:status, account: user.account) }

      it 'creates the owner-scoped mute through the native statement' do
        labels = nil
        expect do
          labels = qsql_labels { post "/api/v1/statuses/#{status.id}/mute", headers: headers }
        end.to change { conversation_mute_count }.by(1)

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body).to include(id: status.id.to_s, muted: true)
        expect(labels).to include('NativeConversationMuteQueries::Insert')
        expect(conversation_mute_id(user.account, status.conversation)).to be_present
      end

      it 'is idempotent and keeps the same row for a reply in the thread' do
        post "/api/v1/statuses/#{status.id}/mute", headers: headers
        mute_id = conversation_mute_id(user.account, status.conversation)
        reply = Fabricate(:status, thread: status)

        expect do
          post "/api/v1/statuses/#{reply.id}/mute", headers: headers
        end.to_not(change { conversation_mute_count })

        expect(response).to have_http_status(200)
        expect(response.parsed_body).to include(id: reply.id.to_s, muted: true)
        expect(conversation_mute_id(user.account, status.conversation)).to eq(mute_id)
      end

      it 'does not burn a sequence value when the mute already exists' do
        post "/api/v1/statuses/#{status.id}/mute", headers: headers
        sequence = conversation_mute_sequence

        expect do
          post "/api/v1/statuses/#{status.id}/mute", headers: headers
        end.to_not(change { conversation_mute_sequence })
        expect(conversation_mute_sequence).to eq(sequence)
        expect(response).to have_http_status(200)
      end

      it 'keeps row ids monotonic across unmute and mute' do
        post "/api/v1/statuses/#{status.id}/mute", headers: headers
        first_id = conversation_mute_id(user.account, status.conversation)

        post "/api/v1/statuses/#{status.id}/unmute", headers: headers
        post "/api/v1/statuses/#{status.id}/mute", headers: headers

        expect(response).to have_http_status(200)
        expect(conversation_mute_id(user.account, status.conversation)).to be > first_id
      end
    end

    describe 'POST /api/v1/statuses/:status_id/unmute' do
      let(:status) { Fabricate(:status, account: user.account) }

      it 'destroys only the current account’s mute through the native statement' do
        other_mute = create_conversation_mute(Fabricate(:account), status.conversation)
        user.account.mute_conversation!(status.conversation)

        labels = nil
        expect do
          labels = qsql_labels { post "/api/v1/statuses/#{status.id}/unmute", headers: headers }
        end.to change { conversation_mute_count }.by(-1)

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body).to include(id: status.id.to_s, muted: false)
        expect(labels).to include('NativeConversationMuteQueries::Owned', 'NativeConversationMuteQueries::Delete')
        expect(conversation_mute_ids(nil, status.conversation)).to eq([other_mute])
      end

      it 'is idempotent and leaves other accounts’ mutes in place' do
        other_mute = create_conversation_mute(Fabricate(:account), status.conversation)

        expect do
          post "/api/v1/statuses/#{status.id}/unmute", headers: headers
        end.to_not(change { conversation_mute_count })

        expect(response).to have_http_status(200)
        expect(response.parsed_body).to include(id: status.id.to_s, muted: false)
        expect(conversation_mute_ids(nil, status.conversation)).to eq([other_mute])
      end
    end
  end

  context 'without an oauth token' do
    let(:status) { Fabricate(:status) }

    it 'does not mute' do
      expect do
        post "/api/v1/statuses/#{status.id}/mute"
      end.to_not(change { conversation_mute_count })

      expect(response).to have_http_status(401)
    end
  end
end
