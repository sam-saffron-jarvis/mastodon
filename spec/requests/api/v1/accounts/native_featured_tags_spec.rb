# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native account featured tags' do
  include_context 'with API authentication', oauth_scopes: 'read:accounts'

  let(:account) { Fabricate(:account) }
  let(:path) { "/api/v1/accounts/#{account.id}/featured_tags" }

  def read_featured_tags(url, request_headers)
    events = []
    observer = ->(*args) { events << args.last.slice(:endpoint, :path, :reason) }
    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') { get url, headers: request_headers }

    [[response.status, response.body, response.headers.values_at('Link', 'ETag', 'Cache-Control', 'Vary')], events]
  end

  def expect_parity(url: path, request_headers: headers, status: 200, route: :native, reason: :supported)
    stock, stock_events = read_featured_tags(url, request_headers)
    candidate, candidate_events = read_featured_tags(url, request_headers.merge('X-Qsql-Native' => '1'))

    expect(stock.first).to eq(status)
    expect(stock_events).to be_empty
    expect(candidate).to eq(stock)
    expect(candidate_events).to eq(route ? [{ endpoint: :account_featured_tags, path: route, reason: }] : [])
    JSON.parse(stock[1])
  end

  it 'returns local featured tags with display casing, counts, dates, and stock order' do
    tag = Fabricate(:tag, name: 'caturday', display_name: 'Caturday')
    status = Fabricate(:status, account:, tags: [tag], created_at: 2.days.ago)
    Fabricate(:status, account:, tags: [tag], visibility: :private)
    featured = Fabricate(:featured_tag, account:, tag:, name: nil)
    other = Fabricate(:featured_tag, account:, name: 'Kittens')
    Fabricate(:featured_tag, tag:)

    result = expect_parity
    expect(expect_parity(request_headers: {})).to eq(result)
    expect(result).to contain_exactly(
      { 'id' => featured.id.to_s, 'name' => 'Caturday', 'url' => short_account_tag_url(username: account.username, tag: 'caturday'),
        'statuses_count' => '1', 'last_status_at' => status.created_at.to_date.iso8601 },
      { 'id' => other.id.to_s, 'name' => 'Kittens', 'url' => short_account_tag_url(username: account.username, tag: 'kittens'),
        'statuses_count' => '0', 'last_status_at' => nil }
    )
  end

  context 'when the account is remote' do
    let(:account) { Fabricate(:remote_account) }

    it 'retains the remote route representation and stored name' do
      tag = Fabricate(:tag, name: 'caturday', display_name: 'Caturday')
      featured = Fabricate(:featured_tag, account:, tag:, name: 'CATurday')

      expect(expect_parity.sole).to include('id' => featured.id.to_s, 'name' => 'CATurday', 'url' => account_with_domain_url(account, 'tagged/caturday'))
    end
  end

  it 'hides tags from suspended targets but returns stock not-found for deleted or missing targets' do
    Fabricate(:featured_tag, account:)
    account.update!(suspended_at: Time.current)

    expect(expect_parity).to eq([])

    account.update!(requested_deletion_at: Time.current)
    expect_parity(status: 404, route: :fallback, reason: :account_not_found)
    expect_parity(url: '/api/v1/accounts/9000000000000000000/featured_tags', status: 404, route: :fallback, reason: :account_not_found)
  end

  it 'does not bypass disabled viewer checks or accept unsupported query options' do
    Fabricate(:featured_tag, account:)

    expect_parity(url: "#{path}?limit=1", route: :fallback, reason: :unsupported_params)

    user.account.update!(suspended_at: Time.current)
    expect_parity(status: 403, route: nil)
  end
end
