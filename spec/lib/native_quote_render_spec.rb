# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NativeQuoteRender, :clean_committed_records, use_transactional_tests: false do
  let(:viewer) { Fabricate(:user).account }
  let(:status) { Fabricate(:status, account: viewer) }
  let(:target) { Fabricate(:status, account: Fabricate(:user).account) }
  let(:render) { described_class.new(status, target, viewer, target.account, nil) }
  let(:pool) { Status.connection_pool }

  before do
    render
    [Status, StatusPin, AccountDomainBlock].each do |model|
      model.load_schema
      model.primary_key
    end
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    pool.clear_query_cache
    pool.release_connection
  end

  it 'reads the stock flags at their own checkpoints without an adapter', :aggregate_failures do
    expect(NativeTimelineRelationshipQueries::RenderReblogged).to receive(:call).once.and_call_original
    expect(NativeTimelineRelationshipQueries::RenderPinned).to receive(:call).once.and_call_original
    expect(NativeQuoteRenderQueries::DomainBlock).to receive(:call).once.and_call_original
    expect(pool).not_to receive(:checkout)

    expect(render.reblogged(target, viewer) { raise 'stock reblog' }).to be(false)
    expect(render.pinned(status, viewer) { raise 'stock pin' }).to be(false)
    expect(render.domain_blocking?(viewer, nil)).to be(false)
  end

  it 'shares the stock pin SELECT cache without hiding a subsequent uncached read', :aggregate_failures do
    StatusPin.cache do
      expect(render.pinned(status, viewer) { raise 'stock pin' }).to be(false)
      Thread.new { StatusPin.with_connection { StatusPin.create!(account_id: viewer.id, status_id: status.id) } }.value

      events = capture_notifications('sql.active_record') { expect(viewer.pinned?(status)).to be(false) }
      expect(events).to include(have_attributes(payload: a_hash_including(name: 'StatusPin Exists?', cached: true)))
    end
    pool.release_connection
    expect(StatusPin.uncached { viewer.pinned?(status) }).to be(true)
  end
end
