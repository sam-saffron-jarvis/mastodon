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

  describe 'private index documents' do
    it 'reads local active mention and kept boost IDs without hydrating their records', :aggregate_failures do
      author = Fabricate(:remote_account)
      status = Fabricate(:status, account: author)
      mentioned = Fabricate(:account)
      booster = Fabricate(:account)
      Fabricate(:mention, status: status, account: mentioned)
      Fabricate(:mention, status: status, silent: true)
      Fabricate(:mention, status: status, account: Fabricate(:remote_account))
      Fabricate(:status, reblog: status, account: booster)
      Fabricate(:status, reblog: status).discard!
      Fabricate(:status, reblog: status, account: Fabricate(:remote_account))
      expect(Mention).not_to receive(:instantiate)
      expect(Account).not_to receive(:instantiate)
      expect(Reblogs::Queries::KeptBoosts).not_to receive(:call)

      documents = StatusSearchSource.private_documents(ids: [status.id])
      events = capture_notifications('sql.qsql') { expect(documents.sole.searchable_by).to eq([mentioned.id, booster.id]) }

      expect(events).to be_empty
    end
  end

  describe 'local rebuild candidates' do
    let(:large_id) { 9_007_199_254_740_993 }
    let(:batches) { [] }
    let(:importer) { described_class.new(batch_size: 2, executor: Concurrent::ImmediateExecutor.new) }

    before do
      account = Fabricate(:account, indexable: false)
      remote_uri = 'https://remote.example/status'
      rows = [
        { id: -8, local: true, uri: remote_uri, reblog_of_id: nil, deleted_at: nil, visibility: :private },
        { id: -7, local: true, uri: nil, reblog_of_id: nil, deleted_at: Time.current, visibility: :public },
        { id: -6, local: false, uri: "#{remote_uri}/original", reblog_of_id: nil, deleted_at: nil, visibility: :public },
        { id: 0, local: true, uri: nil, reblog_of_id: -6, deleted_at: nil, visibility: :public },
        { id: large_id, local: nil, uri: nil, reblog_of_id: nil, deleted_at: nil, visibility: :unlisted },
        { id: large_id + 1, local: false, uri: nil, reblog_of_id: nil, deleted_at: nil, visibility: :direct },
      ]
      # Preserve legacy locality flags instead of letting status validation normalize them.
      rows.each do |attributes|
        record = Status.new(attributes.merge(account: account))
        record.save!(validate: false)
        StatusFixture.write_row(record, uri: nil) if attributes[:uri].nil? && record.uri
      end
      allow(importer).to receive(:in_work_unit) { |ids| batches << ids }
    end

    it 'uses source ID order and keeps boosts, opted-out authors, and non-public visibility' do
      importer.import!

      expect(batches).to eq([[-8, -6], [large_id, large_id + 1]])
    end
  end

  describe 'local mention candidates' do
    it 'scans active local mentions across pages without including silent or remote recipients' do
      author = Fabricate(:account, domain: 'remote.example')
      local_recipient = Fabricate(:account)
      remote_recipient = Fabricate(:account, domain: 'elsewhere.example')
      first, silent, remote, last = Fabricate.times(4, :status, account: author)
      Fabricate(:mention, account: local_recipient, status: first)
      Fabricate(:mention, account: local_recipient, status: silent, silent: true)
      Fabricate(:mention, account: remote_recipient, status: remote)
      Fabricate(:mention, account: local_recipient, status: last)
      importer = described_class.new(batch_size: 1, executor: Concurrent::ImmediateExecutor.new)
      batches = []
      allow(importer).to receive(:in_work_unit) { |ids| batches << ids }

      importer.import!

      expect(batches).to eq([[first.id], [last.id]])
    end
  end
end
