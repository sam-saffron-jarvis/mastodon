# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NotificationRequest do
  describe '#reconsider_existence!' do
    subject { Fabricate(:notification_request) }

    context 'when there are remaining notifications' do
      before do
        Fabricate(:notification, account: subject.account, activity: Fabricate(:status, account: subject.from_account), filtered: true, type: :mention)
        NotificationRequests.reconsider_existence!(subject)
      end

      it 'leaves request intact' do
        expect(NotificationRequests.exists?(subject.id)).to be true
      end

      it 'updates notifications_count' do
        expect(NotificationRequests.find(subject.id).notifications_count).to eq 1
      end
    end

    it 'counts only filtered mentions and quotes for this sender and owner', :aggregate_failures do
      request = subject
      sender = request.from_account
      owner = request.account
      status = Fabricate(:status, account: sender)
      Fabricate(:notification, account: owner, activity: status, filtered: true, type: :mention)
      quote = Fabricate(:quote, status: status, quoted_status: Fabricate(:status, account: owner))
      Fabricate(:notification, account: owner, activity: quote, filtered: true, type: :quote)
      Fabricate(:notification, account: owner, activity: status, filtered: false, type: :mention)
      Fabricate(:notification, account: owner, activity: Fabricate(:follow, account: sender, target_account: owner), filtered: true, type: :follow)
      Fabricate(:notification, activity: status, filtered: true, type: :mention)
      Fabricate(:notification, account: owner, filtered: true, type: :mention)

      NotificationRequests.reconsider_existence!(request)

      expect(NotificationRequests.find(request.id).notifications_count).to eq(2)
      expect(NotificationRequests.filtered_count(owner.id, sender.id, limit: 1)).to eq(1)
    end

    it 'recounts remaining notifications without restoring a stale last status', :aggregate_failures do
      request = subject
      stale = NotificationRequests.find(request.id)
      expect(stale.last_status.id).to eq(request.last_status_id)
      new_status = Fabricate(:status, account: request.from_account)
      Fabricate(:notification, account: request.account, activity: new_status, filtered: true, type: :mention)
      NotificationRequests.update_preview!(request, last_status_id: new_status.id)
      expect(NotificationRequests).to receive(:filtered_count).with(request.account_id, request.from_account_id, limit: described_class::MAX_MEANINGFUL_COUNT).once.and_call_original

      NotificationRequests.reconsider_existence!(stale)

      expect(NotificationRequests.find(stale.id).last_status).to eq(new_status)
      expect(NotificationRequests.find(request.id)).to have_attributes(last_status_id: new_status.id, notifications_count: 1)
    end

    it 'does not delete a request that has been moved to another sender' do
      request = subject
      stale = NotificationRequests.find(request.id)
      new_sender = Fabricate(:account)
      NotificationRequests.reassign_sender!(request, new_sender.id)

      NotificationRequests.reconsider_existence!(stale)

      expect(NotificationRequests.find(request.id).from_account_id).to eq(new_sender.id)
    end

    context 'when there are no notifications' do
      before do
        NotificationRequests.reconsider_existence!(subject)
      end

      it 'removes the request' do
        expect(NotificationRequests.exists?(subject.id)).to be false
      end
    end
  end
end
