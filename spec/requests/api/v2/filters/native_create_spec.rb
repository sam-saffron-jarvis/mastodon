# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Filter creation' do
  include_context 'with API authentication', oauth_scopes: 'write:filters'

  let(:context) { %w(home notifications public thread account) }

  it 'creates a filter for the bearer owner', :aggregate_failures do
    foreign = Fabricate(:account)
    create_filter(title: 'Mute 🐘', context: context, action: 'warn', account_id: foreign.id)
    expect(FilterRepository.new(foreign).categories).to be_empty

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('title' => 'Mute 🐘', 'context' => context, 'filter_action' => 'warn')
    expect(FilterRepository.new(user.account).categories.map(&:title)).to eq(['Mute 🐘'])
  end

  it 'creates a filter and its nested keyword in one request', :aggregate_failures do
    create_filter(title: 'Keyword', context: ['home'], filter_action: 'hide', keywords_attributes: [{ keyword: 'quiet' }])

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch('keywords').pluck('keyword')).to eq(['quiet'])
  end

  context 'with a read-only token and a signed-in session' do
    let(:scopes) { 'read:filters' }

    it 'does not write through the browser session', :aggregate_failures do
      sign_in(user)
      create_filter(title: 'blocked', context: ['home'])

      expect(response).to have_http_status(:forbidden)
      expect(FilterRepository.new(user.account).categories).to be_empty
    end
  end

  def create_filter(payload)
    path = '/api/v2/filters'
    request_headers = headers.merge('Content-Type' => 'application/json')
    post path, params: payload.to_json, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
