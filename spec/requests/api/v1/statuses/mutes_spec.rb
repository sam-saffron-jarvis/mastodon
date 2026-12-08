# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'API V1 Statuses Mutes' do
  let(:user)  { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: scopes) }
  let(:scopes)  { 'write:mutes' }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  describe 'native mute candidate', use_transactional_tests: false do
    after { DatabaseCleaner.clean_with(:deletion, except: %w(settings user_roles username_blocks)) }

    it 'requires both opt-ins and preserves the response across repeated mutes', :aggregate_failures do
      status = Fabricate(:status, account: user.account)
      path = "/api/v1/statuses/#{status.id}/mute"
      experiments = headers.merge('X-Qsql-Write' => '1')
      stock_body = nil

      ClimateControl.modify(QSQL_WRITE_EXPERIMENT: nil) do
        events = capture_notifications('native.write_spike') { post path, headers: experiments }
        expect(events).to be_empty
        stock_body = response.body
      end
      ConversationMute.find_by!(account: user.account, conversation: status.conversation).destroy!

      ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') do
        2.times do
          events = capture_notifications(/\A(?:native\.write_spike|sql\.qsql)\z/) { post path, headers: experiments }
          expect(events.map(&:payload)).to include(a_hash_including(label: 'NativeConversationMuteQueries::Mute'), { endpoint: :status_mute, path: :native, reason: :supported })
          expect(response).to have_http_status(:ok)
          expect(response.body).to eq(stock_body)
        end

        events = capture_notifications('native.write_spike') { post path, headers: headers }
        expect(events).to be_empty
      end
      expect(user.account.conversation_mutes.pluck(:conversation_id)).to eq([status.conversation_id])
    end
  end

  describe 'native unmute candidate', use_transactional_tests: false do
    after { DatabaseCleaner.clean_with(:deletion, except: %w(settings user_roles username_blocks)) }

    it 'matches stock for present and absent mutes and does not delete another account’s row', :aggregate_failures do
      status = Fabricate(:status, account: user.account)
      other_mute = Fabricate(:account).mute_conversation!(status.conversation)
      path = "/api/v1/statuses/#{status.id}/unmute"
      user.account.mute_conversation!(status.conversation)

      post path, headers: headers
      expect(response).to have_http_status(:ok)
      stock_body = response.body
      user.account.mute_conversation!(status.conversation)

      ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') do
        2.times do
          events = capture_notifications(/\A(?:native\.write_spike|sql\.qsql)\z/) { post path, headers: headers.merge('X-Qsql-Write' => '1') }
          expect(events.map(&:payload)).to include(a_hash_including(label: 'NativeConversationMuteQueries::Unmute'), { endpoint: :status_unmute, path: :native, reason: :supported })
          expect(response).to have_http_status(:ok)
          expect(response.body).to eq(stock_body)
        end
      end
      expect(ConversationMute.where(conversation: status.conversation).pluck(:id)).to eq([other_mute.id])
    end
  end

  context 'with an oauth token' do
    describe 'POST /api/v1/statuses/:status_id/mute' do
      let(:status) { Fabricate(:status, account: user.account) }

      before do
        post "/api/v1/statuses/#{status.id}/mute", headers: headers
      end

      it 'is idempotent and returns the conversation mute on a different status in the thread' do
        reply = Fabricate(:status, thread: status)

        expect { post "/api/v1/statuses/#{reply.id}/mute", headers: headers }
          .to not_change(ConversationMute, :count)

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include(id: reply.id.to_s, muted: true)
      end

      it 'creates a conversation mute', :aggregate_failures do
        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(ConversationMute.find_by(account: user.account, conversation_id: status.conversation_id)).to_not be_nil
      end
    end

    describe 'POST /api/v1/statuses/:status_id/unmute' do
      let(:status) { Fabricate(:status, account: user.account) }

      before do
        user.account.mute_conversation!(status.conversation)
        post "/api/v1/statuses/#{status.id}/unmute", headers: headers
      end

      it 'is idempotent and leaves other accounts’ mutes in place' do
        other_mute = Fabricate(:account).mute_conversation!(status.conversation)

        expect { post "/api/v1/statuses/#{status.id}/unmute", headers: headers }
          .to not_change(ConversationMute, :count)

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to include(id: status.id.to_s, muted: false)
        expect(ConversationMute.exists?(other_mute.id)).to be true
      end

      it 'destroys the conversation mute', :aggregate_failures do
        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(ConversationMute.find_by(account: user.account, conversation_id: status.conversation_id)).to be_nil
      end
    end
  end
end
