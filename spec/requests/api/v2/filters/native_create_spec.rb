# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed filter modal authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:filters'

  let(:context) { %w(home notifications public thread account) }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'creates the exact modal filter for the bearer owner', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    create_filter(title: 'Mute 🐘', context: context, action: 'warn')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('title' => 'Mute 🐘', 'context' => context, 'filter_action' => 'warn')
    expect(FilterRepository.new(user.account).categories.map(&:title)).to eq(['Mute 🐘'])
  end

  it 'keeps a nested keyword payload on stock auth and creates its rule', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    create_filter(title: 'Keyword', context: ['home'], filter_action: 'hide', keywords_attributes: [{ keyword: 'quiet' }])

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch('keywords').pluck('keyword')).to eq(['quiet'])
  end

  def create_filter(payload)
    path = '/api/v2/filters'
    request_headers = headers.merge('Content-Type' => 'application/json')
    ApplicationRecord.connection_pool.release_connection
    post path, params: payload.to_json, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
