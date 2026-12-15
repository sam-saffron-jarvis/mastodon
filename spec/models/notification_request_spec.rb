# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NotificationRequest do
  describe '#reconsider_existence!' do
    subject { Fabricate(:notification_request) }

    context 'when there are remaining notifications' do
      before do
        Fabricate(:notification, account: subject.account, activity: Fabricate(:status, account: subject.from_account), filtered: true, type: :mention)
        subject.reconsider_existence!
      end

      it 'leaves request intact' do
        expect(subject.destroyed?).to be false
      end

      it 'updates notifications_count' do
        expect(subject.notifications_count).to eq 1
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

      request.reconsider_existence!

      expect(request.reload.notifications_count).to eq(2)
      expect(NotificationRequests.filtered_count(owner.id, sender.id, limit: 1)).to eq(1)
    end

    context 'when there are no notifications' do
      before do
        subject.reconsider_existence!
      end

      it 'removes the request' do
        expect(subject.destroyed?).to be true
      end
    end
  end
end
