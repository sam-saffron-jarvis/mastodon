# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed profile directory authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:statuses'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    Setting.profile_directory = true
    UserRole.everyone
  end

  it 'retains the signed-in domain exclusions on the shipped web request', :aggregate_failures do
    visible = Fabricate(:account, domain: 'visible.example', discoverable: true)
    hidden = Fabricate(:account, domain: 'hidden.example', discoverable: true)
    visible.create_account_stat!
    hidden.create_account_stat!
    Fabricate(:account_domain_block, account: user.account, domain: hidden.domain)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    get_directory('order=new&local=false&limit=20')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to include(visible.id.to_s).and not_include(hidden.id.to_s)
    expect(response.headers['Cache-Control']).not_to include('public')
  end

  it 'keeps extra query fields on the existing path' do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    get_directory('order=active&local=true&limit=20&unused=1')

    expect(response).to have_http_status(:ok)
  end

  def get_directory(query)
    path = "/api/v1/directory?#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
