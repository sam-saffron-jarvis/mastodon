# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Account featured tags read' do
  include_context 'with API authentication', oauth_scopes: 'read:accounts'

  let(:account) { Fabricate(:account) }
  let(:path) { "/api/v1/accounts/#{account.id}/featured_tags" }

  def read_featured_tags(url, request_headers)
    get url, headers: request_headers
    [response.status, response.body, response.headers.values_at('Link', 'ETag', 'Cache-Control', 'Vary')]
  end

  def expect_header_independence(url: path, request_headers: headers, status: 200)
    ordinary = read_featured_tags(url, request_headers)
    expect(ordinary.first).to eq(status)
    expect(read_featured_tags(url, request_headers.merge('X-Qsql-Native' => '1'))).to eq(ordinary)
    JSON.parse(ordinary[1])
  end

  it 'returns local featured tags with display casing, counts, dates, and stock order' do
    tag = Fabricate(:tag, name: 'caturday', display_name: 'Caturday')
    status = Fabricate(:status, account:, tags: [tag], created_at: 2.days.ago)
    Fabricate(:status, account:, tags: [tag], visibility: :private)
    featured = create_featured_tag(account:, tag:)
    other = create_featured_tag(account:, name: 'Kittens')
    create_featured_tag(tag:)

    result = expect_header_independence
    expect(expect_header_independence(request_headers: {})).to eq(result)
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
      featured = create_featured_tag(account:, tag:, name: 'CATurday')

      expect(expect_header_independence.sole).to include('id' => featured.id.to_s, 'name' => 'CATurday', 'url' => account_with_domain_url(account, 'tagged/caturday'))
    end
  end

  it 'hides tags from suspended targets but returns stock not-found for deleted or missing targets' do
    create_featured_tag(account:)
    account.update!(suspended_at: Time.current)

    expect(expect_header_independence).to eq([])

    account.update!(requested_deletion_at: Time.current)
    expect_header_independence(status: 404)
    expect_header_independence(url: '/api/v1/accounts/9000000000000000000/featured_tags', status: 404)
  end

  it 'does not bypass disabled viewer checks or accept unsupported query options' do
    create_featured_tag(account:)

    expect_header_independence(url: "#{path}?limit=1")

    user.account.update!(suspended_at: Time.current)
    expect_header_independence(status: 403)
  end
  it 'keeps an out-of-range ID on the not-found response' do
    expect_header_independence(url: '/api/v1/accounts/9223372036854775808/featured_tags', status: 404)
  end

  it 'reads the list once and does not load the tag list for a suspended account', :aggregate_failures do
    first = create_featured_tag(account:, name: 'Caturday')
    second = create_featured_tag(account:, name: 'Kittens')

    events = capture_notifications('sql.qsql') { get path, headers: headers }
    expect(response).to have_http_status(200)
    expect(response.parsed_body.pluck(:id)).to contain_exactly(first.id.to_s, second.id.to_s)
    expect(events.count { |event| event.payload[:label] == 'NativeFeaturedTagQueries::ForAccount' }).to eq(1)

    account.update_column(:suspended_at, Time.current)
    events = capture_notifications('sql.qsql') { get path, headers: headers }
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to be_empty
    expect(events.map { |event| event.payload[:label] }).not_to include('NativeFeaturedTagQueries::ForAccount')
  end
end
