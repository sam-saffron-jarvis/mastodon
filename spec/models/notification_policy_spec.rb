# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NotificationPolicy do
  describe '#summarize!' do
    subject { Fabricate(:notification_policy) }

    let(:sender) { Fabricate(:account) }
    let(:suspended_sender) { Fabricate(:account) }

    before do
      Fabricate.times(2, :notification, account: subject.account, activity: Fabricate(:status, account: sender), filtered: true, type: :mention)
      Fabricate(:notification_request, account: subject.account, from_account: sender)

      Fabricate(:notification, account: subject.account, activity: Fabricate(:status, account: suspended_sender), filtered: true, type: :mention)
      Fabricate(:notification_request, account: subject.account, from_account: suspended_sender)

      AccountLifecycle::Availability.suspend!(suspended_sender)

      subject.summarize!
    end

    it 'sets pending_requests_count and pending_notifications_count' do
      expect(subject).to have_attributes(
        pending_requests_count: 1,
        pending_notifications_count: 2
      )
    end
  end

  describe 'persisting policy changes' do
    let(:owner) { Fabricate(:account) }

    it 'does not overwrite unrelated fields from another writer or touch a no-op save', :aggregate_failures do
      policy = NotificationPolicy.create!(account: owner, updated_at: 1.day.ago)
      stale = NotificationPolicy.find_by(account: owner)
      original_updated_at = stale.updated_at

      travel_to(1.hour.ago) { policy.update!(for_not_following: :drop) }
      stale.update!(for_bots: :filter)
      stale.reload

      expect(stale).to have_attributes(for_not_following: 'drop', for_bots: 'filter')
      expect(stale.updated_at).to be > original_updated_at
      expect { stale.update!(for_bots: :filter) }.not_to change { stale.reload.updated_at }
    end

    it 'leaves the winning policy intact when another creation collides' do
      losing_policy = NotificationPolicy.new(account: owner, for_bots: :drop)
      winning_policy = NotificationPolicy.create!(account: owner, for_bots: :filter)

      expect do
        ApplicationRecord.transaction(requires_new: true) { losing_policy.save! }
      end.to raise_error(Mastodon::Persistence::RecordNotUnique)

      expect(NotificationPolicy.find_by(account: owner)).to have_attributes(id: winning_policy.id, for_bots: 'filter')
    end

    it 'rolls back updates with the caller transaction' do
      policy = NotificationPolicy.create!(account: owner)

      ApplicationRecord.transaction(requires_new: true) do
        policy.update!(for_bots: :drop)
        expect(NotificationPolicy.find_by(account: owner).for_bots).to eq('drop')
        raise ActiveRecord::Rollback
      end

      expect(policy.reload.for_bots).to eq('accept')
    end
  end

  describe 'for_bots attribute' do
    subject { Fabricate(:notification_policy) }

    it 'defaults to accept' do
      expect(subject.for_bots).to eq 'accept'
    end

    it 'can be set to filter' do
      subject.update!(for_bots: 'filter')
      expect(subject.reload.for_bots).to eq 'filter'
    end

    it 'can be set to drop' do
      subject.update!(for_bots: 'drop')
      expect(subject.reload.for_bots).to eq 'drop'
    end

    it 'can be set to accept' do
      subject.update!(for_bots: 'accept')
      expect(subject.reload.for_bots).to eq 'accept'
    end

    it 'validates input' do
      expect do
        subject.update!(for_bots: 'block')
      end.to raise_error(ArgumentError, "'block' is not a valid for_bots")
    end
  end
end
