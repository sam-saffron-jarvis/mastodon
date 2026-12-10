# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PostStatusService::ImmediateCreation, :clean_committed_records, use_transactional_tests: false do
  let(:account) { Fabricate(:account) }
  let(:attributes) { { text: 'A plain quote', visibility: :public, media_attachments: [], ordered_media_attachment_ids: [] } }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
  end

  it 'builds the same status and inverse as the unscoped account collection without a checkout', :aggregate_failures do
    stock_owner = Account.find(account.id)
    stock = stock_owner.statuses.new(attributes)
    account
    pool = Status.connection_pool
    pool.release_connection
    expect(pool.active_connection?).to be_falsey
    allow(pool).to receive(:checkout).and_call_original

    expect(described_class.send(:ordinary_quote_build?, account, attributes)).to be(true)
    draft = described_class.send(:build_quote_draft, account, attributes)

    expect(pool).not_to have_received(:checkout)
    expect(draft.attributes).to eq(stock.attributes)
    expect(draft.account).to equal(account)
    expect(account.association(:statuses).target.sole).to equal(draft)
    expect(account.association(:statuses)).not_to be_loaded
  end

  it 'declines an existing collection or a scoped status relation', :aggregate_failures do
    Status.where(text: 'a custom default').scoping do
      expect(described_class.send(:ordinary_quote_build?, account, attributes)).to be(false)
    end
    expect(described_class.send(:ordinary_quote_build?, account, attributes.merge(deleted_at: Time.current))).to be(false)
    account.statuses.build(text: 'a pending draft')
    expect(described_class.send(:ordinary_quote_build?, account, attributes)).to be(false)
  end
end
