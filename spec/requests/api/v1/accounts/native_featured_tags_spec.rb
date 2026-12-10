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
  context 'with committed browser fixtures', :clean_committed_records, use_transactional_tests: false do
    before do
      allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
      user.update!(current_sign_in_at: Time.current)
      token.update!(last_used_at: Time.current)
    end

    it 'keeps an out-of-range canonical id on the stock 404 response' do
      url = '/api/v1/accounts/9223372036854775808/featured_tags'
      stock = read_featured_tags(url, headers.merge('Cookie' => 'other=1'))
      expect(stock.first).to eq(404)
      ApplicationRecord.connection_pool.release_connection
      expect(NativeFeaturedTagQueries::ApiAccount).not_to receive(:call)

      expect(read_featured_tags(url, headers)).to eq(stock)
    end

    it 'uses the stock public payload and visibility checks without Rails reads' do
      featured = create_featured_tag(account:, name: 'Caturday')
      [nil, Time.current].each do |suspended_at|
        account.update_column(:suspended_at, suspended_at)
        stock = read_featured_tags(path, headers.merge('Cookie' => 'other=1'))
        expect(JSON.parse(stock[1]).pluck('id')).to eq(suspended_at ? [] : [featured.id.to_s])
        ApplicationRecord.connection_pool.release_connection

        reads = capture_notifications(/\A(?:sql\.(?:active_record|qsql)|instantiation\.active_record)\z/) do
          expect(read_featured_tags(path, headers)).to eq(stock)
        end
        expect(reads.map(&:name).uniq).to eq(['sql.qsql'])
        expect(reads.filter_map { |event| event.payload[:label] }).to include('NativeFeaturedTagQueries::ApiAccount')
      end
    end
  end

end
