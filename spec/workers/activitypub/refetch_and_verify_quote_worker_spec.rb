# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityPub::RefetchAndVerifyQuoteWorker do
  let(:worker) { described_class.new }
  let(:service) { instance_double(ActivityPub::VerifyQuoteService, call: true) }

  describe '#perform' do
    before { stub_service }

    let(:account) { Fabricate(:account, domain: 'example.com') }
    let(:status)  { Fabricate(:status, account: account) }
    let(:quote)   { Fabricate(:quote, status: status, quoted_status: nil) }
    let(:url) { 'https://example.com/quoted-status' }
    let(:approval_uri) { 'https://example.com/approval-uri' }

    it 'sends the status to the service' do
      worker.perform(quote.id, url, { 'approval_uri' => approval_uri })

      expect(service).to have_received(:call).with(quote, approval_uri, fetchable_quoted_uri: url, request_id: anything)
    end

    context 'with the old format' do
      it 'sends the status to the service' do
        worker.perform(quote.id, url)

        expect(service).to have_received(:call).with(quote, nil, fetchable_quoted_uri: url, request_id: anything)
      end
    end

    it 'returns nil for non-existent record' do
      result = worker.perform(123_123_123, url)

      expect(result).to be(true)
    end
  end

  context 'when verifying a committed self-quote', :clean_committed_records, use_transactional_tests: false do
    let(:account) { Fabricate(:account, domain: 'example.com') }
    let(:quoted_status) { Fabricate(:status, account: account) }
    let(:status) { Fabricate(:status, account: account) }
    let!(:quote) { Fabricate(:quote, status: status, quoted_status: quoted_status) }

    it 'distributes a changed quote once, after the persisted acceptance and counter', :aggregate_failures do
      expect(DistributionWorker).to receive(:perform_async).with(status.id, { 'update' => true }).once.and_wrap_original do |enqueue, *args|
        expect(Quote.find(quote.id)).to be_accepted
        expect(quoted_status.reload.quotes_count).to eq(1)
        enqueue.call(*args)
      end

      worker.perform(quote.id, quoted_status.uri)
      worker.perform(quote.id, quoted_status.uri)

      expect(quote.reload).to be_accepted
      expect(quoted_status.reload.quotes_count).to eq(1)
      expect(DistributionWorker).to have_enqueued_sidekiq_job(status.id, { 'update' => true })
    end
  end

  def stub_service
    allow(ActivityPub::VerifyQuoteService)
      .to receive(:new)
      .and_return(service)
  end
end
