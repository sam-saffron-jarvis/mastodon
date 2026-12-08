# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native lists' do
  include_context 'with API authentication', oauth_scopes: 'read:lists'

  let!(:lists) do
    [Fabricate(:list, account: user.account, title: 'Zebra & cats', replies_policy: :none, exclusive: true),
     Fabricate(:list, account: user.account, title: 'A mïxed list', replies_policy: :followed),
     Fabricate(:list, account: user.account, title: 'My list', replies_policy: :list)]
  end

  before { Fabricate(:list, title: 'Another account’s list') }

  def read_lists(path, request_headers)
    events = []
    observer = ->(*args) { events << args.last.slice(:endpoint, :path, :reason) }
    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') { get path, headers: request_headers }

    [[response.status, response.body, response.headers.values_at('Content-Type', 'Link', 'ETag', 'Cache-Control', 'Vary')], events]
  end

  def expect_parity(path: '/api/v1/lists', request_headers: headers, status: 200, route: :native, reason: :supported)
    stock, stock_events = read_lists(path, request_headers)
    candidate, candidate_events = read_lists(path, request_headers.merge('X-Qsql-Native' => '1'))

    expect(stock.first).to eq(status)
    expect(stock_events).to be_empty
    expect(candidate).to eq(stock)
    expect(candidate_events).to eq(route ? [{ endpoint: :lists, path: route, reason: }] : [])
    JSON.parse(stock[1])
  end

  it 'returns only the viewer’s lists, using the stock serializer and array order' do
    expect(expect_parity).to match_array(lists.map do |list|
      { 'id' => list.id.to_s, 'title' => list.title, 'replies_policy' => list.replies_policy, 'exclusive' => list.exclusive }
    end)
  end

  it 'keeps missing, wrong-scope and suspended credentials on stock' do
    expect_parity(request_headers: {}, status: 401, route: nil)
    write_token = Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:lists')
    expect_parity(request_headers: { 'Authorization' => "Bearer #{write_token.token}" }, status: 403, route: nil)

    user.account.update!(suspended_at: Time.current)
    expect_parity(status: 403, route: nil)
  end

  it 'leaves show on stock without dispatching the index reader' do
    expect(expect_parity(path: "/api/v1/lists/#{lists.first.id}", route: nil)).to include('id' => lists.first.id.to_s)
  end

  it 'leaves all non-boot query shapes on stock' do
    %w(limit=0 max_id=42 title=cats title=one&title=two title[]=many title[nested]=cats format=json unknown=).each do |query|
      expect_parity(path: "/api/v1/lists?#{query}", route: :fallback, reason: :unsupported_params)
    end
  end
end
