# frozen_string_literal: true

require 'rails_helper'

RSpec.describe StatusEdit do
  describe '#reblog?' do
    it 'returns false' do
      record = described_class.new

      expect(record).to_not be_a_reblog
    end
  end

  describe 'validations' do
    it 'requires an existing status' do
      status = Fabricate(:status)

      expect(described_class.new(status_id: status.id)).to be_valid
      expect(described_class.new(status_id: 0)).to_not be_valid
    end
  end

  describe 'Posting::History.append!' do
    let(:status) { Fabricate(:status, text: 'Original') }
    let(:account) { Fabricate(:account) }

    it 'rejects an invalid revision before inserting or charging' do
      edit = Posting::History.capture(status, account_id: account.id)
      edit.status_id = nil

      expect(edit).to_not be_valid
      expect { Posting::History.append!(edit, rate_limit: true) }
        .to raise_error(Mastodon::Persistence::RecordInvalid)
      expect(status.reload.edits).to be_empty
      expect(RateLimiter.new(account, family: :statuses).to_headers.fetch('X-RateLimit-Remaining')).to eq('300')
    end

    it 'cannot append a captured snapshot to a different post' do
      edit = Posting::History.capture(status)
      edit.status_id = Fabricate(:status).id
      expect { Posting::History.append!(edit) }.to raise_error(Mastodon::Persistence::RecordInvalid)
    end

    it 'appends and returns a persisted revision without mutating the snapshot' do
      edit = Posting::History.capture(status, account_id: account.id)
      saved = Posting::History.append!(edit)

      expect(edit).to_not be_persisted
      expect(saved).to be_persisted
      expect(saved).to have_attributes(text: 'Original', status_id: status.id, account_id: account.id)
      expect(saved.status).to equal(status)
    end

    it 'appends inside the caller transaction without opening a nested write transaction' do
      edit = Posting::History.capture(status, account_id: account.id)
      expect(Status).to receive(:write).once.and_call_original

      Status.write { |db, transaction| Posting::History.append_in!(db, transaction, edit) }

      expect(status.reload.edits.map(&:text)).to eq(['Original'])
    end

    it 'charges the edit rate limit only when requested and refunds a rolled back append' do
      limiter = RateLimiter.new(account, family: :statuses)

      Posting::History.record!(status, account_id: account.id, rate_limit: false)
      expect(limiter.to_headers.fetch('X-RateLimit-Remaining')).to eq('300')

      Posting::History.record!(status, account_id: account.id)
      expect(limiter.to_headers.fetch('X-RateLimit-Remaining')).to eq('299')

      ApplicationRecord.transaction(requires_new: true) do
        Posting::History.record!(status, account_id: account.id)
        raise ActiveRecord::Rollback
      end
      expect(limiter.to_headers.fetch('X-RateLimit-Remaining')).to eq('299')
    end
  end
end
