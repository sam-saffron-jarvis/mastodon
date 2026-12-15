# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Admin::DistributeAnnouncementNotificationWorker do
  let(:worker) { described_class.new }

  describe '#perform' do
    context 'with missing record' do
      it 'runs without error' do
        expect { worker.perform(nil) }.to_not raise_error
      end
    end

    context 'with valid announcement' do
      let(:announcement) { Fabricate(:announcement) }
      let!(:user) { Fabricate :user, confirmed_at: 3.days.ago }

      it 'sends the announcement via email', :inline_jobs do
        emails = capture_emails { worker.perform(announcement.id) }

        expect(emails.size)
          .to eq(1)
        expect(emails.first)
          .to have_attributes(
            to: [user.email],
            subject: I18n.t('user_mailer.announcement_published.subject')
          )
      end
    end
  end

  describe Announcements::Distribution do
    it 'uses the same eligible accounts for preview and delivery and resumes after the last ID' do
      stub_const('Announcements::Distribution::BATCH_SIZE', 1)
      first = Fabricate(:user, confirmed_at: 1.day.ago)
      Fabricate(:user, confirmed_at: nil)
      Fabricate(:user, account: Fabricate(:account, suspended_at: 1.day.ago))
      Fabricate(:user, account: Fabricate(:account, requested_deletion_at: 1.day.ago))
      last = Fabricate(:user, confirmed_at: 1.day.ago)

      expect(described_class.recipient_count).to eq(2)
      expect(described_class.batches(cursor: nil).to_a).to eq([[[first.id], first.id], [[last.id], last.id]])
      expect(described_class.batches(cursor: first.id).to_a).to eq([[[last.id], last.id]])
    end

    it 'does not let a second sender claim the same announcement' do
      announcement = Fabricate(:announcement)
      described_class.enqueue!(announcement.id)
      expect { described_class.enqueue!(announcement.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
    end

    it 'rechecks publication after authorization and never queues a rolled-back send' do
      announcement = Fabricate(:announcement)
      expect(Admin::DistributeAnnouncementNotificationWorker).not_to receive(:perform_async)
      ApplicationRecord.transaction(requires_new: true) do
        described_class.enqueue!(announcement.id)
        raise ActiveRecord::Rollback
      end
      expect(announcement.reload.notification_sent_at).to be_nil
      announcement.unpublish!
      expect { described_class.enqueue!(announcement.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
    end
  end
end
