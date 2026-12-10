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

  it 'fills a missing target attachment with the same row, order and cache key as Rails', :aggregate_failures do
    attachment = Fabricate(:media_attachment, account_id: target.account_id, status_id: target.id)
    other_copy = Status.find(target.id)
    presenter = described_class.new(status, other_copy, viewer, target.account, nil)
    described_class.prepare_direct_reads
    pool.release_connection
    pool.clear_query_cache
    allow(pool).to receive(:checkout).and_call_original
    expect(NativeQuoteRenderQueries::Media.variant).to receive(:compile!).once.and_call_original

    Status.cache do
      presenter.load(other_copy, :media_attachments)
      expect(other_copy.association(:media_attachments).target.map(&:id)).to eq([attachment.id])
      expect(pool).not_to have_received(:checkout)
      cached = capture_notifications('sql.active_record') do
        expect(Status.find(target.id).media_attachments.map(&:id)).to eq([attachment.id])
      end
      expect(cached).to include(have_attributes(payload: a_hash_including(name: 'MediaAttachment Load', cached: true)))
    end
  end

  it 'reads the stock Everyone role without a Rails checkout', :aggregate_failures do
    user = viewer.user
    expected = UserRole.everyone
    described_class.prepare_direct_reads
    pool.release_connection
    pool.clear_query_cache
    expect(pool).not_to receive(:checkout)

    role = render.everyone_role(viewer, user) { raise 'stock role lookup' }

    expect(role).to eq(expected)
    expect(role.attributes).to eq(expected.attributes)
  end

  it 'builds the stock unsaved stat with its inverse on an exact direct miss', :aggregate_failures do
    copy = Status.find(status.id)
    presenter = described_class.new(copy, target, viewer, target.account, nil)
    described_class.prepare_direct_reads
    pool.release_connection
    pool.clear_query_cache
    expect(NativeQuoteRenderQueries::StatusStat.variant).to receive(:compile!).once.and_call_original
    expect(pool).not_to receive(:checkout)

    presenter.load(copy, :status_stat)
    stat = copy.status_stat

    expect(stat).to be_new_record
    expect(stat.status).to equal(copy)
    expect(stat).to have_attributes(status_id: copy.id, replies_count: 0, reblogs_count: 0, favourites_count: 0, quotes_count: 0)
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
