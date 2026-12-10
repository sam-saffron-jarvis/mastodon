# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Direct hashtag-free quote reconciliation', :clean_committed_records, use_transactional_tests: false do
  let!(:status) { Fabricate(:status, text: 'A post with a quote', visibility: :public) }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    Status._reflect_on_association(:tags).through_reflection.klass.load_schema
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

  it 'populates the stock tag cache before another request attaches a tag', :aggregate_failures do
    tag = Fabricate(:tag, name: 'afterquotesample')
    other_copy = Status.find(status.id)
    status.account
    pool = Tag.connection_pool
    pool.clear_query_cache
    pool.release_connection
    expect(NativeStatusCreationQueries::QuoteReconciliationTags).to receive(:call).once.and_call_original

    Tag.cache do
      pool.query_cache.compute_if_absent([:unrelated_quote_predicate, []]) { ActiveRecord::Result.empty }
      ProcessHashtagsService.new.call(status, quote_reconciliation: true)
      Thread.new { Status.with_connection { Status.find(other_copy.id).tags << tag } }.value
      events = capture_notifications('sql.active_record') { expect(other_copy.tags.to_a).to be_empty }
      expect(events).to include(have_attributes(payload: a_hash_including(name: 'Tag Load', cached: true)))
    end

    expect(Tag.uncached { status.reload.tags.to_a }).to eq([tag])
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
