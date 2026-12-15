# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Profile directory authorization' do
  include_context 'with API authentication', oauth_scopes: 'write:statuses'

  before do
    Setting.profile_directory = true
    UserRole.everyone
  end

  it 'retains the signed-in domain exclusions on the shipped web request', :aggregate_failures do
    visible = Fabricate(:account, domain: 'visible.example', discoverable: true)
    hidden = Fabricate(:account, domain: 'hidden.example', discoverable: true)
    visible.create_account_stat!
    hidden.create_account_stat!
    Fabricate(:account_domain_block, account: user.account, domain: hidden.domain)

    get_directory('order=new&local=false&limit=20')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to include(visible.id.to_s).and not_include(hidden.id.to_s)
    expect(response.headers['Cache-Control']).not_to include('public')
  end

  it 'does not apply an invalid bearer’s domain exclusions', :aggregate_failures do
    visible = Fabricate(:account, domain: 'hidden.example', discoverable: true)
    visible.create_account_stat!
    Fabricate(:account_domain_block, account: user.account, domain: visible.domain)

    get '/api/v1/directory?order=active&unused=1', headers: { 'Authorization' => 'Bearer invalid' }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to include(visible.id.to_s)
  end

  def get_directory(query)
    get "/api/v1/directory?#{query}", headers: headers
  end
end
