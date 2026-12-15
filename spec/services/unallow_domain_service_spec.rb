# frozen_string_literal: true

require 'rails_helper'

RSpec.describe UnallowDomainService do
  subject { described_class.new }

  let(:bad_domain) { 'evil.org' }
  let!(:bad_account) { Fabricate(:account, username: 'badguy666', domain: bad_domain) }
  let!(:bad_status_harassment) { Fabricate(:status, account: bad_account, text: 'You suck') }
  let!(:bad_status_mean) { Fabricate(:status, account: bad_account, text: 'Hahaha') }
  let!(:bad_attachment) { Fabricate(:media_attachment, account: bad_account, status: bad_status_mean, file: attachment_fixture('attachment.jpg')) }
  let!(:already_banned_account) { Fabricate(:account, username: 'badguy', domain: bad_domain, suspended: true, silenced: true) }
  let!(:domain_allow) { Fabricate(:domain_allow, domain: bad_domain) }

  context 'with limited federation mode', :inline_jobs do
    before do
      allow(Rails.configuration.x.mastodon).to receive(:limited_federation_mode).and_return(true)
    end

    describe '#call' do
      it 'makes the domain not allowed and removes accounts from that domain' do
        expect { subject.call(domain_allow) }
          .to change { bad_domain_allowed }.from(true).to(false)
          .and change { bad_domain_account_exists }.from(true).to(false)

        expect { already_banned_account.reload }.to raise_error(ActiveRecord::RecordNotFound)
        expect { bad_status_harassment.reload }.to raise_error(ActiveRecord::RecordNotFound)
        expect { bad_status_mean.reload }.to raise_error(ActiveRecord::RecordNotFound)
        expect { bad_attachment.reload }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end

  context 'with limited federation mode and asynchronous removal' do
    before do
      allow(Rails.configuration.x.mastodon).to receive(:limited_federation_mode).and_return(true)
    end

    it 'suspends only exact-domain accounts before queueing the deletion', :aggregate_failures do
      subdomain_account = Fabricate(:account, domain: "sub.#{bad_domain}")
      stub_const('AccountLifecycle::BATCH_SIZE', 1)
      allow(AfterUnallowDomainWorker).to receive(:perform_async).and_wrap_original do |enqueue, domain|
        expect(bad_account.reload).to be_suspended
        expect(already_banned_account.reload).to be_suspended
        expect(NativeDomainAllow).to be_allowed(domain)
        enqueue.call(domain)
      end

      expect { subject.call(domain_allow) }
        .to change { bad_account.reload.suspended? }.from(false).to(true)
        .and change { already_banned_account.reload.suspended_at }
        .and not_change { subdomain_account.reload.suspended_at }
        .and enqueue_sidekiq_job(AfterUnallowDomainWorker).with(bad_domain)
      expect(NativeDomainAllow).to_not be_allowed(bad_domain)
    end
  end

  context 'without limited federation mode' do
    before do
      allow(Rails.configuration.x.mastodon).to receive(:limited_federation_mode).and_return(false)
    end

    describe '#call' do
      it 'makes the domain not allowed but preserves accounts from the domain' do
        expect { subject.call(domain_allow) }
          .to change { bad_domain_allowed }.from(true).to(false)
          .and not_change { bad_domain_account_exists }.from(true)

        expect { bad_status_harassment.reload }.to_not raise_error
        expect { bad_status_mean.reload }.to_not raise_error
        expect { bad_attachment.reload }.to_not raise_error
      end
    end
  end

  describe 'standalone allowlist revocation', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'suspends only the matching domain through the deployed writer grant', :aggregate_failures do
      other = Fabricate(:account, domain: "sub.#{bad_domain}")
      with_standalone_writer { AccountLifecycle.suspend_unallowed_domain_accounts(bad_domain) }
      expect(bad_account.reload).to be_suspended
      expect(other.reload).to_not be_suspended
    end
  end

  def bad_domain_allowed
    NativeDomainAllow.allowed?(bad_domain)
  end

  def bad_domain_account_exists
    Account.exists?(domain: bad_domain)
  end
end
