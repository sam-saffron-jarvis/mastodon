# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NativeQuoteBlockReads, :clean_committed_records, use_transactional_tests: false do
  let!(:actor) { Fabricate(:account) }
  let!(:target) { Fabricate(:account) }
  let(:pool) { Block.connection_pool }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    Block.load_schema
    Block.primary_key
    pool.release_connection
  end

  it 'fills the exact Rails cache key on a direct miss without checking out an adapter', :aggregate_failures do
    expect(NativeStatusCreationQueries::QuoteBlockingPair).to receive(:call).once.and_call_original
    allow(pool).to receive(:checkout).and_call_original

    Block.cache do
      expect(described_class.blocking?(actor, target)).to be(false)
      expect(pool).not_to have_received(:checkout)

      Thread.new { Block.with_connection { Block.create!(account: actor, target_account: target) } }.value
      events = capture_notifications('sql.active_record') { expect(actor.blocking?(target)).to be(false) }
      expect(events).to include(have_attributes(payload: a_hash_including(name: 'Block Exists?', cached: true)))
    end
    expect(Block.uncached { actor.blocking?(target) }).to be(true)
  end

  it 'uses the stock cached absence when the directed block was committed by another request', :aggregate_failures do
    # Use a separate instance so the native call has not initialized its collection.
    stock_actor = Account.find(actor.id)
    pool.release_connection
    expect(NativeStatusCreationQueries::QuoteBlockingPair).not_to receive(:call)

    Block.cache do
      expect(stock_actor.blocking?(target)).to be(false)
      pool.release_connection
      Thread.new { Block.with_connection { Block.create!(account: actor, target_account: target) } }.value
      expect(described_class.blocking?(actor, target)).to be(false)
    end
  end
end
