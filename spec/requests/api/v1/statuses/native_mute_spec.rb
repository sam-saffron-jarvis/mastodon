# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed status mute read boundary', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:mutes') }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  before do
    UserRole.everyone
  end

  it 'selects the kept status and preserves the stock mute action', :aggregate_failures do
    status = Fabricate(:status, account: user.account)
    expect(StatusGraphQueries::FindStatus).to receive(:call).with(anything, id: status.id).once.and_call_original

    expect { post_action(status) }.to change { conversation_mute_count }.by(1)
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, muted: true)
  end

  it 'does not mute an inaccessible direct status', :aggregate_failures do
    status = Fabricate(:status, visibility: :direct)
    expect(StatusGraphQueries::FindStatus).to receive(:call).with(anything, id: status.id).once.and_call_original

    expect { post_action(status) }.not_to(change { conversation_mute_count })
    expect(response).to have_http_status(:not_found)
  end

  it 'uses the same visible status boundary to unmute only the acting account', :aggregate_failures do
    status = Fabricate(:status, account: user.account)
    other_mute = create_conversation_mute(Fabricate(:account), status.conversation)
    user.account.mute_conversation!(status.conversation)
    expect(StatusGraphQueries::FindStatus).to receive(:call).with(anything, id: status.id).once.and_call_original

    post_action(status, action: 'unmute')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(muted: false)
    expect(conversation_mute_ids(nil, status.conversation)).to eq([other_mute])
  end

  it 'does not mute a discarded post', :aggregate_failures do
    status = Fabricate(:status, account: user.account)
    status.discard!
    expect { post_action(status) }.not_to(change { conversation_mute_count })
    expect(response).to have_http_status(:not_found)
  end

  def post_action(status, action: 'mute')
    path = "/api/v1/statuses/#{status.id}/#{action}"
    headers
    ApplicationRecord.connection_pool.release_connection
    post path, headers: headers, env: { 'REQUEST_URI' => path }
  end
end
