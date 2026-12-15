# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed profile editor read authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'profile'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'returns the token owner’s editable profile under the existing profile scope', :aggregate_failures do
    user.account.update!(display_name: 'Owner profile', note: 'Owner bio')
    Fabricate(:account, display_name: 'Other profile', note: 'Other bio')
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    read_profile

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: user.account_id.to_s, display_name: 'Owner profile', note: 'Owner bio')
    expect(response.headers['Cache-Control']).not_to include('public')
  end

  it 'does not reuse an owner after the controller declines a captured token', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).once.and_call_original
    expect(NativeApiAuth).to receive(:profile_read_request?).at_least(:once).and_call_original
    expect(NativeApiAuth).to receive(:request_snapshot).with(anything, path: '/api/v1/profile').and_return(nil)
    expect(NativeApiAuthQueries::StatusCreateOwner).not_to receive(:call)
    expect(Doorkeeper::AccessToken).to receive(:by_token).with(token.token).and_call_original

    read_profile

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:id]).to eq(user.account_id.to_s)
  end

  it 'does not admit a profile update to the read shortcut' do
    path = '/api/v1/profile'
    request_headers = headers
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)
    ApplicationRecord.connection_pool.release_connection

    patch path, headers: request_headers, params: { display_name: 'Denied' }, env: { 'REQUEST_URI' => path }

    expect(response).to have_http_status(:forbidden)
  end

  def read_profile
    path = '/api/v1/profile'
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
