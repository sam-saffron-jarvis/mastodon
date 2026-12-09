# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native graph domain block write', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:blocks'

  let!(:user) { Fabricate(:user) }
  let(:domain) { 'example.com' }
  let(:blocks) { user.account.domain_blocks }
  let(:cache_keys) { ["exclude_domains_for:#{user.account_id}", ['exclude_domains', user.account_id, domain], "follow_recommendations/#{user.account_id}"] }

  around do |example|
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') { example.run }
  end

  before do
    allow(AfterAccountDomainBlockWorker).to receive(:perform_async)
  end

  after do
    Account.where(id: user.account_id).delete_all
  end

  it 'creates a block and preserves the enqueue even when the domain is already blocked', :aggregate_failures do
    cache_keys.each { |key| Rails.cache.write(key, :cached) }
    expect(block_domain(domain)).to include(endpoint: :domain_block, path: :native)
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to eq({})
    expect(blocks.sole.domain).to eq(domain)
    expect(Rails.cache.read_multi(*cache_keys)).to eq({})

    cache_keys.each { |key| Rails.cache.write(key, :cached) }
    expect(block_domain(domain)).to include(path: :native)
    expect(blocks.count).to eq(1)
    expect(Rails.cache.read_multi(*cache_keys).values).to eq([:cached] * 3)
    expect(AfterAccountDomainBlockWorker).to have_received(:perform_async).with(user.account_id, domain).twice
  end

  it 'keeps normalization, invalid domains and normalized duplicates on stock', :aggregate_failures do
    raw_domain = 'Example.COM/'
    expect(block_domain(raw_domain)).to include(path: :stock)
    expect(response).to have_http_status(200)
    expect(blocks.sole.domain).to eq(domain)
    expect(AfterAccountDomainBlockWorker).to have_received(:perform_async).with(user.account_id, raw_domain).once

    stock = block_domain(raw_domain, opt_in: false)
    expect(stock).to be_nil
    expect(response).to have_http_status(422)
    stock_body = response.parsed_body
    expect(block_domain(raw_domain)).to include(path: :stock)
    expect(response.parsed_body).to eq(stock_body)
    expect(block_domain('example com')).to include(path: :stock)
    expect(response).to have_http_status(422)
    expect(AfterAccountDomainBlockWorker).to have_received(:perform_async).once
  end

  def block_domain(value, opt_in: true)
    request_headers = opt_in ? headers.merge('X-Qsql-Write' => '1') : headers
    events = capture_notifications('native.write_spike') do
      post '/api/v1/domain_blocks', headers: request_headers, params: { domain: value }, as: :json
    end
    events.sole.payload unless events.empty?
  end
end
