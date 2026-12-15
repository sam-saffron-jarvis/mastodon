# frozen_string_literal: true

require 'rails_helper'

RSpec.describe EmailSubscription do
  describe '#confirmed?' do
    it 'returns true when confirmed' do
      subject.confirmed_at = Time.now.utc
      expect(subject.confirmed?).to be true
    end

    it 'returns false when not confirmed' do
      subject.confirmed_at = nil
      expect(subject.confirmed?).to be false
    end
  end

  describe '#confirm!' do
    subject { Fabricate(:email_subscription) }

    it 'records confirmation time without overwriting a confirmation from another request' do
      stale = described_class.find(subject.id)
      subject.confirm!
      expect(subject.confirmed_at).to_not be_nil

      travel 1.hour do
        stale.confirm!
        expect(stale.confirmed_at).to eq(subject.confirmed_at)
        expect(stale.updated_at).to eq(subject.updated_at)
      end
    end
  end

  describe 'Callbacks' do
    subject { Fabricate(:email_subscription) }

    it 'generates token and delivers confirmation email', :inline_jobs do
      emails = capture_emails { subject }

      expect(subject.confirmed_at).to be_nil
      expect(subject.confirmation_token).to_not be_nil
      expect(emails.size).to eq(1)
      expect(emails.first)
        .to have_attributes(
          to: contain_exactly(subject.email),
          subject: eq(I18n.t('email_subscription_mailer.confirmation.subject', name: subject.account.username, domain: Rails.configuration.x.local_domain))
        )
    end
    it 'does not send a confirmation for a rolled back subscription', :inline_jobs do
      account = Fabricate(:account)
      emails = capture_emails do
        ApplicationRecord.transaction(requires_new: true) do
          Fabricate(:email_subscription, account: account)
          raise ActiveRecord::Rollback
        end
      end

      expect(emails).to be_empty
      expect(described_class.count_for_account(account.id)).to eq(0)
    end
  end

  describe 'owner-scoped subscription reads' do
    it 'counts and visits only the account’s confirmed subscribers across ID batches', :aggregate_failures do
      account = Fabricate(:account)
      first = Fabricate(:email_subscription, account:, confirmed_at: Time.current)
      Fabricate(:email_subscription, confirmed_at: Time.current)
      Fabricate(:email_subscription, account:)
      last = Fabricate(:email_subscription, account:, confirmed_at: Time.current)
      stub_const('EmailSubscription::BATCH_SIZE', 1)

      ids = []
      described_class.each_confirmed_id(account.id) { |id| ids << id }

      expect(ids).to eq([first.id, last.id])
      expect(described_class.confirmed_count_for(account.id)).to eq(2)
      expect(described_class.count_for_account(account.id)).to eq(3)
    end

    it 'removes only the deleted publisher’s subscriptions through the account cascade' do
      removed = Fabricate(:email_subscription)
      retained = Fabricate(:email_subscription)

      removed.account.destroy!

      expect { removed.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(retained.reload).to be_persisted
    end
  end

  describe '.purge_all', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'deletes every captured batch using the existing write grant' do
      first = Fabricate(:email_subscription)
      last = Fabricate(:email_subscription, confirmed_at: Time.current)
      stub_const('EmailSubscription::BATCH_SIZE', 1)

      with_standalone_writer { Admin::EmailSubscriptionsPurgeWorker.new.perform }

      expect { first.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect { last.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(described_class.count).to be_zero
    end
  end

  describe '.admin_accounts_with_subscribers' do
    it 'counts subscriptions per local account and excludes remote and unsubscribed accounts' do
      local = Fabricate(:account)
      remote = Fabricate(:account, domain: 'example.com')
      Fabricate(:account)
      Fabricate(:email_subscription, account: local)
      Fabricate(:email_subscription, account: local, confirmed_at: Time.current)
      Fabricate(:email_subscription, account: remote)

      expect(described_class.admin_accounts_with_subscribers)
        .to contain_exactly(have_attributes(account: local, subscriber_count: 2))
    end
  end
end
