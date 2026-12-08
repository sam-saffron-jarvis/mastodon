# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Importer::StatusesIndexImporter do
  describe 'import!' do
    let(:pool) { Concurrent::FixedThreadPool.new(5) }
    let(:importer) { described_class.new(batch_size: 123, executor: pool) }

    before { Fabricate(:status) }

    it 'indexes relevant statuses' do
      expect { importer.import! }.to update_index(StatusesIndex)
    end
  end

  context 'when importing with different CLI batch sizes' do
    let(:account) { Fabricate(:account) }
    let(:voter) { Fabricate(:account) }
    let(:statuses) { Fabricate.times(4, :status, account:) }

    before do
      statuses.each do |status|
        FavouriteRepository.create!(account:, status: status)
        BookmarkRepository.create_or_find!(account:, status: status)
        poll = Fabricate(:poll, account:, status: status)
        Fabricate(:poll_vote, account: voter, poll: poll)
      end
    end

    [2, 2.5, 3.0].each do |limit|
      it "matches stock importer work units for batch size #{limit}" do
        importer = described_class.new(batch_size: limit, executor: Concurrent::ImmediateExecutor.new)
        batches = []
        # Only replace the transport-facing work unit. Exercise all actual scans.
        allow(importer).to receive(:in_work_unit) { |ids| batches << ids }

        importer.import!

        page_size = limit.to_i
        expected = statuses.map(&:id).each_slice(page_size).to_a
        expected = expected.take(1) if page_size < limit
        # Status, Favourite, PollVote and Bookmark have an identical ID order
        # in this fixture; there are no mentions. Each source honors the limit.
        expect(batches).to eq(expected * 4)
      end
    end
  end
end
