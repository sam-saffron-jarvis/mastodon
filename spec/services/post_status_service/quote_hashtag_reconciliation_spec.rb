# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Direct hashtag-free quote reconciliation', :clean_committed_records, use_transactional_tests: false do
  let!(:status) { Fabricate(:status, text: 'A post with a quote', visibility: :public) }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
  end

  it 'installs the sampled empty association without a Rails checkout', :aggregate_failures do
    status.account
    pool = Tag.connection_pool
    pool.clear_query_cache
    pool.release_connection
    expect(NativeStatusCreationQueries::QuoteReconciliationTags).to receive(:call).once.and_call_original
    expect(pool).not_to receive(:checkout)

    ProcessHashtagsService.new.call(status, quote_reconciliation: true)

    expect(status.association(:tags)).to be_loaded
    expect(status.association(:tags).target).to be_empty
  end

  it 'reconciles tags sampled from a real attachment, not an assumed empty new post', :aggregate_failures do
    tag = Fabricate(:tag, name: 'latequote')
    Status.find(status.id).tags << tag
    status.account
    pool = Tag.connection_pool
    pool.clear_query_cache
    pool.release_connection
    expect(NativeStatusCreationQueries::QuoteReconciliationTags).to receive(:call).once.and_call_original

    ProcessHashtagsService.new.call(status, quote_reconciliation: true)

    expect(status.reload.tags).to be_empty
  end
end
