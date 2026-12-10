# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed profile endorsements authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:accounts'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'keeps target exclusions and account-ID pagination on the canonical read', :aggregate_failures do
    profile = Fabricate(:account)
    visible = Fabricate(:account)
    hidden = Fabricate(:account, suspended: true)
    Fabricate(:account_pin, account: profile, target_account: visible)
    Fabricate(:account_pin, account: profile, target_account: hidden)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    request_endorsements(:get, "/api/v1/accounts/#{profile.id}/endorsements?limit=1")

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to contain_exactly(include(id: visible.id.to_s))
    expect(response).to include_pagination_headers(
      next: api_v1_account_endorsements_url(profile.id, limit: 1, max_id: visible.id),
      prev: api_v1_account_endorsements_url(profile.id, limit: 1, since_id: visible.id)
    )
  end

  it 'does not admit an endorsement write to the read shortcut' do
    target = Fabricate(:account)
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    request_endorsements(:post, "/api/v1/accounts/#{target.id}/endorse")

    expect(response).to have_http_status(:forbidden)
  end

  def request_endorsements(verb, path)
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    public_send(verb, path, headers: request_headers, env: { 'REQUEST_URI' => path })
  end
end
