# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountSearch::PublicStatuses do
  let(:account) { Fabricate(:account, indexable: indexable) }

  before do
    allow(Chewy).to receive(:enabled?).and_return(true)
  end

  describe '.enqueue_sync' do
    let(:indexable) { true }

    it 'schedules import only when the indexable flag becomes true' do
      account.update!(indexable: false)
      Sidekiq::Worker.clear_all

      expect { account.update!(indexable: true) }
        .to enqueue_sidekiq_job(AddToPublicStatusesIndexWorker).with(account.id)
      expect(RemoveFromPublicStatusesIndexWorker.jobs).to be_empty
    end

    it 'schedules removal only when the indexable flag becomes false' do
      expect { account.update!(indexable: false) }
        .to enqueue_sidekiq_job(RemoveFromPublicStatusesIndexWorker).with(account.id)
      expect(AddToPublicStatusesIndexWorker.jobs).to be_empty
    end
  end

  describe '.indexability' do
    let(:indexable) { false }

    it 'reads a single boolean without constructing an account and distinguishes missing rows' do
      id = account.id
      allow(Account).to receive(:instantiate).and_call_original

      events = capture_notifications('sql.qsql') do
        expect(described_class.indexability(id)).to be false
        expect(described_class.indexability(-8080)).to be_nil
      end

      expect(events.map { |event| event.payload[:label] }).to eq(['AccountSearch::Queries::Indexability'] * 2)
      expect(Account).not_to have_received(:instantiate)
    end
  end

  describe '.import' do
    let(:indexable) { true }

    it 'imports only kept public originals owned by this account' do
      post = Fabricate(:status, account:)
      Fabricate(:status, account:, visibility: :unlisted)
      Fabricate(:status, account:, reblog: Fabricate(:status))
      Fabricate(:status, account:).discard!
      expect(PublicStatusesIndex).to receive(:import).once.with([post])
      described_class.import(account.id)
    end
  end
end
