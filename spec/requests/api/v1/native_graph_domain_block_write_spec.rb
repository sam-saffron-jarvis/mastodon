# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Relationship domain block write', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:blocks'

  let!(:user) { Fabricate(:user) }
  let(:domain) { 'example.com' }
  let(:cache_keys) { ["exclude_domains_for:#{user.account_id}", ['exclude_domains', user.account_id, domain], "follow_recommendations/#{user.account_id}"] }

  before do
    allow(AfterAccountDomainBlockWorker).to receive(:perform_async)
  end

  after do
    Account.by_ids(user.account_id).each(&:delete)
  end

  it 'creates a block and preserves the enqueue even when the domain is already blocked', :aggregate_failures do
    cache_keys.each { |key| Rails.cache.write(key, :cached) }
    block_domain(domain)
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to eq({})
    expect(blocked_domains).to eq([domain])
    expect(Rails.cache.read_multi(*cache_keys)).to eq({})

    cache_keys.each { |key| Rails.cache.write(key, :cached) }
    block_domain(domain)
    expect(blocked_domains).to eq([domain])
    expect(Rails.cache.read_multi(*cache_keys).values).to eq([:cached] * 3)
    expect(AfterAccountDomainBlockWorker).to have_received(:perform_async).with(user.account_id, domain).twice
  end

  it 'distinguishes exact matches from normalized duplicates and invalid domains', :aggregate_failures do
    raw_domain = 'Example.COM/'
    block_domain(raw_domain)
    expect(response).to have_http_status(200)
    expect(blocked_domains).to eq([domain])
    expect(AfterAccountDomainBlockWorker).to have_received(:perform_async).with(user.account_id, raw_domain).once

    block_domain(raw_domain, legacy_header: false)
    expect(response).to have_http_status(422)
    stock_body = response.parsed_body
    block_domain(raw_domain)
    expect(response.parsed_body).to eq(stock_body)
    block_domain('example com')
    expect(response).to have_http_status(422)
    expect(AfterAccountDomainBlockWorker).to have_received(:perform_async).once
  end

  def blocked_domains
    AccountDomainBlock.domains_for_account(user.account_id)
  end

  def block_domain(value, legacy_header: true)
    request_headers = legacy_header ? headers.merge('X-Qsql-Write' => '1') : headers
    post '/api/v1/domain_blocks', headers: request_headers, params: { domain: value }, as: :json
  end
end
