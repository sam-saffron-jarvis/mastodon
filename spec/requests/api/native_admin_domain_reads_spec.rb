# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native admin federation domain reads' do
  include_context 'with API authentication', user_fabricator: :admin_user, oauth_scopes: 'admin:read'

  def get_index(resource, params, native:)
    request_headers = headers.merge('Accept' => 'application/json')
    request_headers['X-Qsql-Native'] = '1' if native
    events = []
    callback = ->(*, payload) { events << payload.values_at(:endpoint, :path, :reason) }
    ActiveSupport::Notifications.subscribed(callback, 'native.web_client_read') do
      get "/api/v1/admin/#{resource}", headers: request_headers, params:
    end
    [response.status, response.body, response.headers.slice('Link', 'Content-Type', 'Cache-Control', 'Vary'), events]
  end

  let(:resource) { 'domain_allows' }
  let!(:rows) { Fabricate.times(6, :domain_allow) }

  it 'returns identical bytes and cursor links on descending and forward pages', :aggregate_failures do
    [
      { limit: 3 },
      { limit: 2, since_id: rows[0].id, max_id: rows[5].id },
      { limit: 2, min_id: rows[1].id, max_id: rows[5].id, since_id: rows[5].id },
      { min_id: rows[5].id },
    ].each do |params|
      stock = get_index(resource, params, native: false)
      expect(stock.first).to eq(200)
      expect(get_index(resource, params, native: true)).to eq(stock.first(3) + [[[:"admin_#{resource}", :native, :supported]]])
    end
  end

  it 'leaves an unsupported cursor to stock on both arms' do
    params = { max_id: '', limit: 2 }
    stock = get_index(resource, params, native: false)
    expect(get_index(resource, params, native: true)).to eq(stock.first(3) + [[[:"admin_#{resource}", :fallback, :unsupported_params]]])
  end
end
