# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Scheduler::UserCleanupScheduler do
  subject { described_class.new }

  let!(:new_unconfirmed_user) { Fabricate(:user) }
  let!(:old_unconfirmed_user) { Fabricate(:user) }
  let!(:confirmed_user)       { Fabricate(:user) }
  let!(:moderation_note)      { Fabricate(:account_moderation_note, account: Fabricate(:account), target_account: old_unconfirmed_user.account) }
  let!(:webauthn_credential)  { Fabricate(:webauthn_credential, user_id: old_unconfirmed_user.id) }

  describe '#perform' do
    before do
      # Update already-existing users because initialization overrides `confirmation_sent_at`
      new_unconfirmed_user.update!(confirmed_at: nil, confirmation_sent_at: Time.now.utc)
      old_unconfirmed_user.update!(confirmed_at: nil, confirmation_sent_at: 10.days.ago)
      confirmed_user.update!(confirmed_at: 1.day.ago, confirmation_sent_at: 10.days.ago)
    end

    it 'deletes the old unconfirmed user and metadata while preserving confirmed user and newer unconfirmed user' do
      expect { subject.perform }
        .to change { User.exists?(old_unconfirmed_user.id) }
        .from(true).to(false)
        .and change { Account.exists?(old_unconfirmed_user.account_id) }
        .from(true).to(false)
        .and change { AccountModerationNote.about_account(moderation_note.target_account_id) }
        .from([moderation_note]).to([])
        .and change { WebauthnCredential.count_for_user(webauthn_credential.user_id) }
        .from(1).to(0)
      expect_preservation_of(new_unconfirmed_user)
      expect_preservation_of(confirmed_user)
    end

    it 'rolls back an expired account and its metadata if the deletion fails', :aggregate_failures do
      allow(AccountQueries::Delete).to receive(:call).and_wrap_original do |query, db, **binds|
        query.call(db, **binds)
        raise IOError, 'expired registration deletion interrupted'
      end

      # Isolate the flush in a savepoint, as the scheduler normally runs
      # without the outer transaction used by the spec fixtures.
      expect do
        Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) { subject.perform }
      end.to raise_error(IOError, 'expired registration deletion interrupted')

      expect_preservation_of(old_unconfirmed_user)
      expect(AccountModerationNote.about_account(moderation_note.target_account_id)).to eq([moderation_note])
      expect(WebauthnCredential.count_for_user(old_unconfirmed_user.id)).to eq(1)
    end

    it 'queues only expired discarded posts in ID order, including the cutoff', :aggregate_failures do
      now = Time.current.floor
      cutoff = now - described_class::DISCARDED_STATUSES_MAX_AGE_DAYS.days
      owner = confirmed_user.account
      first = Fabricate(:status, account: owner, deleted_at: cutoff - 1.second)
      second = Fabricate(:status, account: owner, deleted_at: cutoff)
      Fabricate(:status, account: owner, deleted_at: cutoff + 1.second)
      Fabricate(:status, account: owner)
      stub_const('StatusCleanup::Discarded::BATCH_SIZE', 1)
      RemovalWorker.clear

      travel_to(now) { subject.perform }

      jobs = RemovalWorker.jobs.pluck('args')
      expect(jobs).to eq([first.id, second.id].map { |id| [id, { 'immediate' => true, 'skip_streaming' => true }] })
    end

    it 'expires only old unconfirmed email subscriptions, including at the cutoff', :aggregate_failures do
      now = Time.current.floor
      cutoff = now - described_class::UNCONFIRMED_ACCOUNTS_MAX_AGE_DAYS.days
      publisher = Fabricate(:account)
      expired = travel_to(cutoff - 1.second) { Fabricate(:email_subscription, account: publisher) }
      at_cutoff = travel_to(cutoff) { Fabricate(:email_subscription, account: publisher) }
      confirmed = travel_to(cutoff) { Fabricate(:email_subscription, account: publisher, confirmed_at: Time.current) }
      unconfirmed = Fabricate(:email_subscription, account: publisher)
      stub_const('EmailSubscription::BATCH_SIZE', 1)

      travel_to(now) { subject.perform }

      expect { expired.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect { at_cutoff.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(confirmed.reload).to be_confirmed
      expect(unconfirmed.reload).not_to be_confirmed
    end

    it 'retains a subscription that confirms after selection but before deletion' do
      record = travel_to(10.days.ago) { Fabricate(:email_subscription) }
      allow(EmailSubscriptionQueries::DeleteByIds).to receive(:call).and_wrap_original do |query, db, **binds|
        record.confirm!
        query.call(db, **binds)
      end

      subject.perform

      expect(record.reload).to be_confirmed
    end

    private

    def expect_preservation_of(user)
      expect(User.exists?(user.id))
        .to be true
      expect(Account.exists?(user.account_id))
        .to be true
    end
  end
end
