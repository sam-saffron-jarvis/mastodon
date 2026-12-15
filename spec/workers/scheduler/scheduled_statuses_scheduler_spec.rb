# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Scheduler::ScheduledStatusesScheduler do
  let(:worker) { described_class.new }
  let(:account) { Fabricate(:account) }

  describe 'perform' do
    before do
      PublishScheduledStatusWorker.clear
    end

    it 'SS-JOB-01 enqueues one publisher per due row, in primary-key order' do
      now = Time.now.utc
      due_past = create_scheduled_status(account: account, scheduled_at: now - 1.minute)
      due_boundary = create_scheduled_status(account: account, scheduled_at: now + 5.minutes)
      null_at = create_scheduled_status(account: account, scheduled_at: nil)
      future = create_scheduled_status(account: account, scheduled_at: now + 5.minutes + 2.seconds)

      expect { worker.perform }.to_not raise_error

      jobs = PublishScheduledStatusWorker.jobs
      expect(jobs.pluck('args')).to eq([[due_past.id], [due_boundary.id]])
      # Sidekiq omits "at" when the timestamp is already in the past.
      expect(jobs.pluck('at')).to eq([nil, due_boundary.scheduled_at.to_f])
      expect(jobs.map { |job| job['args'].first }).to_not include(null_at.id, future.id)
    end

    it 'SS-JOB-02 does not deliver or execute the publisher' do
      create_scheduled_status(account: account, scheduled_at: Time.now.utc - 1.minute, params: { text: 'not yet' })

      expect { worker.perform }.to_not(change { Status.kept_count_for_account(account.id) })
      expect(PublishScheduledStatusWorker.jobs.size).to eq 1
    end
  end
end
