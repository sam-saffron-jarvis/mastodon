# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Scheduler::SuspendedUserCleanupScheduler do
  let(:worker) { described_class.new }

  describe 'perform' do
    it 'queues due requests from the oldest ID page, not newer requests or requests beyond the limit' do
      stub_const('Scheduler::SuspendedUserCleanupScheduler::MAX_DELETIONS_PER_JOB', 2)
      due = Fabricate(:account_deletion_request, created_at: 2.months.ago)
      recent = Fabricate(:account_deletion_request, created_at: 1.day.ago)
      outside_page = Fabricate(:account_deletion_request, created_at: 2.months.ago)

      expect { worker.perform }.to enqueue_sidekiq_job(Admin::AccountDeletionWorker).with(due.account_id)
      expect(Admin::AccountDeletionWorker).to_not have_enqueued_sidekiq_job(recent.account_id)
      expect(Admin::AccountDeletionWorker).to_not have_enqueued_sidekiq_job(outside_page.account_id)
    end

    it 'leaves pending requests alone when the pull queue is busy' do
      Fabricate(:account_deletion_request, created_at: 2.months.ago)
      queue = instance_double(Sidekiq::Queue, size: described_class::MAX_PULL_SIZE + 1)
      allow(Sidekiq::Queue).to receive(:new).with('pull').and_return(queue)

      worker.perform

      expect(Admin::AccountDeletionWorker).to_not have_enqueued_sidekiq_job
    end
  end
end
