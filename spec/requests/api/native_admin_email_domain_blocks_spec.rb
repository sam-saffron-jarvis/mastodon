# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native admin email domain block index' do
  include_context 'with API authentication', user_fabricator: :admin_user, oauth_scopes: 'admin:read:email_domain_blocks'

  def read_index(params, native: false)
    events = []
    request_headers = headers.merge('Accept' => 'application/json')
    request_headers['X-Qsql-Native'] = '1' if native
    ActiveSupport::Notifications.subscribed(->(*, payload) { events << payload.values_at(:endpoint, :path) }, 'native.web_client_read') do
      get '/api/v1/admin/email_domain_blocks', headers: request_headers, params:
    end
    [response.status, response.body, response.headers.slice('Link', 'Content-Type', 'Cache-Control', 'Vary'), events]
  end

  it 'preserves cursor links and seven-day histories, including empty days and repeat visitors', :aggregate_failures do
    first = Fabricate(:email_domain_block)
    Fabricate(:email_domain_block, allow_with_approval: true)
    first.history.add('a')
    first.history.add('a')
    first.history.add('b', 3.days.ago)

    [{ limit: 2 }, { limit: 1, min_id: first.id }, { max_id: first.id }].each do |params|
      stock = read_index(params)
      expect(stock.first).to eq(200)
      expect(read_index(params, native: true)).to eq(stock.first(3) + [[[:admin_email_domain_blocks, :native]]])
    end
  end

  it 'keeps unsupported cursor forms on the stock path' do
    params = { max_id: '', limit: 2 }
    stock = read_index(params)
    expect(read_index(params, native: true)).to eq(stock.first(3) + [[[:admin_email_domain_blocks, :fallback]]])
  end
end
