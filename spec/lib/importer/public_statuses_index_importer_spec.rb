# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Importer::PublicStatusesIndexImporter do
  describe 'import!' do
    let(:pool) { Concurrent::FixedThreadPool.new(5) }
    let(:importer) { described_class.new(batch_size: 123, executor: pool) }

    before { Fabricate(:status, account: Fabricate(:account, indexable: true)) }

    it 'indexes relevant statuses' do
      expect { importer.import! }.to update_index(PublicStatusesIndex)
    end
  end

  describe 'public rebuild batches' do
    let(:executor) { Concurrent::ImmediateExecutor.new }
    let(:importer) { described_class.new(batch_size: 2, executor: executor) }
    let(:account) { Fabricate(:account, indexable: true) }
    let(:client) { instance_double(Elasticsearch::Client) }
    let(:progress) { [] }
    let(:failures) { [] }

    before do
      importer.on_progress { |result| progress << result }
      importer.on_failure { |error| failures << error }
      allow(PublicStatusesIndex).to receive(:client).and_return(client)
    end

    it 'indexes kept public originals by ID in batches, regardless of locality' do
      first = Fabricate(:status, account: account, text: 'A public original')
      Fabricate(:status, account: account, visibility: :unlisted)
      Fabricate(:status, account: account, visibility: :private)
      Fabricate(:status, account: account, reblog: first)
      Fabricate(:status, account: account, deleted_at: Time.current)
      Fabricate(:status, account: Fabricate(:account, indexable: false))
      second = Fabricate(:status, account: Fabricate(:account, domain: 'remote.invalid', indexable: true))
      third = Fabricate(:status, account: account)
      requests = []
      allow(client).to receive(:bulk) do |index:, body:|
        requests << [index, body.map { |entry| entry.fetch(:index).fetch(:_id) }.sort]
        { 'errors' => false }
      end

      importer.import!

      expect(requests).to eq([[PublicStatusesIndex.index_name, [first.id, second.id]], [PublicStatusesIndex.index_name, [third.id]]])
      expect(progress).to eq([[2, 0], [1, 0]])
      expect(failures).to be_empty
    end

    context 'with a numeric CLI batch size' do
      let(:importer) { described_class.new(batch_size: batch_size, executor: executor) }
      let(:requests) { [] }

      before do
        allow(client).to receive(:bulk).with(index: PublicStatusesIndex.index_name, body: anything) do |body:, **|
          requests << body.map { |entry| entry.fetch(:index).fetch(:_id) }.sort
          { 'errors' => false }
        end
      end

      {
        'an empty source' => [2, 0, []],
        'an exact integer batch' => [2, 2, [2]],
        'a fractional limit' => [2.5, 4, [2]],
        'a whole-valued float' => [3.0, 4, [3, 1]],
      }.each do |label, (batch_size, count, sizes)|
        context "with #{label}" do
          let(:batch_size) { batch_size }

          it 'uses the integer SQL limit and compares the batch length to the original size' do
            ids = Array.new(count) { Fabricate(:status, account: account).id }

            importer.import!

            expect(requests).to eq(sizes.map { |size| ids.shift(size) })
            expect(progress).to eq(sizes.map { |size| [size, 0] })
            expect(failures).to be_empty
          end
        end
      end
    end

    it 'streams only the selected author’s public originals without rechecking replica opt-in', :aggregate_failures do
      account.update_column(:indexable, false)
      first = Fabricate(:status, account: account)
      Fabricate(:status, account: account, visibility: :unlisted)
      Fabricate(:status, account: account, reblog: first)
      Fabricate(:status, account: account).discard!
      Fabricate(:status)
      second = Fabricate(:status, account: account)
      batches = []

      StatusSearchSource.each_account_public_document_batch(account.id, limit: 1) { |rows| batches << rows.map(&:id) }

      expect(batches).to eq([[first.id], [second.id]])
      expect(StatusSearchSource.public_documents(ids: [first.id, second.id])).to be_empty
    end

    it 'reloads eligibility before composing and does not delete skipped IDs' do
      status = Fabricate(:status, account: account)
      allow(client).to receive(:bulk)
      allow(importer).to receive(:in_work_unit).and_wrap_original do |work_unit, ids, &block|
        expect(ids).to eq([status.id])
        account.update_column(:indexable, false)
        work_unit.call(ids, &block)
      end

      importer.import!

      expect(client).to_not have_received(:bulk)
      expect(progress).to eq([[0, 0]])
      expect(failures).to be_empty
    end
  end
end
