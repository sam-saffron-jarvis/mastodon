# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native graph domain unblock write', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:blocks'

  let!(:user) { Fabricate(:user) }
  let!(:other_user) { Fabricate(:user) }
  let(:domain) { 'xn--bcher-kva.example' }
  let(:cache_keys) { ["exclude_domains_for:#{user.account_id}", ['exclude_domains', user.account_id, domain], "follow_recommendations/#{user.account_id}"] }

  around do |example|
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') { example.run }
  end

  before do
    allow(AfterAccountDomainBlockWorker).to receive(:perform_async)
  end

  after do
    Account.where(id: [user.account_id, other_user.account_id]).delete_all
  end

  it 'normalizes the raw domain, deletes only the actor’s block and preserves no-op caches', :aggregate_failures do
    user.account.block_domain!(domain)
    other = other_user.account.block_domain!(domain)
    cache_keys.each { |key| Rails.cache.write(key, :cached) }

    expect(unblock_domain('Bücher.Example/')).to include(endpoint: :domain_unblock, path: :native)
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to eq({})
    expect(user.account.domain_blocks.reload).to be_empty
    expect(other.reload.domain).to eq(domain)
    expect(Rails.cache.read_multi(*cache_keys)).to eq({})

    cache_keys.each { |key| Rails.cache.write(key, :cached) }
    expect(unblock_domain(domain)).to include(path: :native)
    expect(response).to have_http_status(200)
    expect(Rails.cache.read_multi(*cache_keys).values).to eq([:cached] * 3)
    expect(AfterAccountDomainBlockWorker).to_not have_received(:perform_async)
  end

  it 'retains the stock no-op when the permitted domain is absent', :aggregate_failures do
    expect(unblock_domain([domain])).to include(path: :stock)
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to eq({})
  end

  def unblock_domain(value)
    capture_notifications('native.write_spike') do
      delete '/api/v1/domain_blocks', headers: headers.merge('X-Qsql-Write' => '1'), params: { domain: value }, as: :json
    end.sole.payload
  end
end
