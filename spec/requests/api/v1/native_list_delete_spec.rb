# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed list deletion authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:lists'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'deletes the owned list and membership through the existing cleanup path', :aggregate_failures do
    list = Fabricate(:list, account: user.account)
    member = Lists::Membership.create!(list:, account: user.account)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original
    expect(FeedManager.instance).to receive(:clean_feeds!).with(:list, [list.id]).once.and_call_original

    delete_list(list)

    expect(response).to have_http_status(:ok)
    expect(response.body).to eq('{}')
    expect(Lists::List.exists?(id: list.id)).to be false
    expect(Lists::Membership.exists?(id: member.id)).to be false
  end

  it 'does not delete or clean the feed of another viewer’s list', :aggregate_failures do
    list = Fabricate(:list)
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original
    expect(FeedManager.instance).not_to receive(:clean_feeds!)

    delete_list(list)

    expect(response).to have_http_status(:not_found)
    expect(Lists::List.exists?(id: list.id)).to be true
  end

  def delete_list(list)
    path = "/api/v1/lists/#{list.id}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    delete path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
