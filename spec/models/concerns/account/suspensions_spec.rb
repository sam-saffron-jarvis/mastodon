# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountLifecycle::Availability do
  subject { Fabricate(:account) }

  describe 'the suspended account filter' do
    let!(:suspended_account) { Fabricate :account, suspended: true }

    before { Fabricate :account, suspended: false }

    it 'returns accounts that are suspended' do
      expect(AccountFilter.new(status: 'suspended').page(1))
        .to contain_exactly(suspended_account)
    end
  end

  describe '#suspended_locally?' do
    context 'when the account is not suspended' do
      it { is_expected.to_not be_suspended_locally }
    end

    context 'when the account is suspended locally' do
      before { subject.update!(suspended_at: 1.day.ago, suspension_origin: :local) }

      it { is_expected.to be_suspended_locally }
    end

    context 'when the account is suspended remotely' do
      before { subject.update!(suspended_at: 1.day.ago, suspension_origin: :remote) }

      it { is_expected.to_not be_suspended_locally }
    end
  end

  describe '.suspend!' do
    it 'marks the account as suspended and creates a deletion request' do
      expect { described_class.suspend!(subject) }
        .to change(subject, :suspended?).from(false).to(true)
        .and change(subject, :suspended_locally?).from(false).to(true)
        .and(change { AccountDeletionRequest.for_account(subject.id).present? }.from(false).to(true))
    end

    context 'when the account is of a local user' do
      subject { local_user_account }

      let!(:local_user_account) { Fabricate(:user, email: 'foo+bar@domain.org').account }

      it 'creates a canonical domain block' do
        expect { described_class.suspend!(subject) }
          .to change { CanonicalEmailBlock.block?(subject.user_email) }.from(false).to(true)
      end

      context 'when a canonical domain block already exists for that email' do
        before { Fabricate(:canonical_email_block, email: subject.user_email) }

        it 'does not raise an error' do
          expect { described_class.suspend!(subject) }
            .to_not raise_error
        end
      end
    end
  end

  describe '.restore!' do
    it 'clears the suspension, pending deletion request, and canonical email block' do
      account = Fabricate(:user, email: 'restore+tag@example.org').account
      described_class.suspend!(account)
      request = account.deletion_request

      described_class.restore!(account)

      expect(account.reload).to have_attributes(suspended_at: nil, suspension_origin: nil, deletion_request: nil)
      expect { request.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(CanonicalEmailBlock.block?(account.user_email)).to be false
    end
  end

  context 'with committed account lifecycle writes', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'retains the grace period if another snapshot already requested deletion' do
      account = Fabricate(:account)
      stale = Account.find(account.id)
      expect(stale.deletion_request).to be_nil

      with_standalone_writer do
        described_class.request_deletion!(account)
        request = AccountDeletionRequest.for_account(account.id)

        expect { described_class.request_deletion!(stale, date: 1.minute.from_now) }
          .not_to change { AccountDeletionRequest.oldest_first(limit: 100).map(&:id) }
        expect(stale.deletion_request).to eq(request)
      end
    end

    it 'serializes a suspension and a deletion request for the same account' do
      account = Fabricate(:account)
      first_transition = Thread.current
      second_transition = nil

      with_standalone_writer do
        allow(AccountDeletionRequestQueries::Insert).to receive(:call).and_wrap_original do |insert, db, **binds|
          request = insert.call(db, **binds)
          if Thread.current == first_transition
            second_transition = Thread.new { described_class.request_deletion!(Account.find(account.id)) }
            raise 'the second transition did not wait for the account lock' unless wait_for_lock_waiter
          end
          request
        end

        described_class.suspend!(account)
        second_transition.value
      end

      expect(AccountDeletionRequest.oldest_first(limit: 100).count { |row| row.account_id == account.id }).to eq(1)
      expect(account.reload).to be_suspended_locally
      expect(account).to be_deleted
    ensure
      second_transition&.join
    end

    it 'restores a suspension even if the caller saw the account before it was suspended' do
      account = Fabricate(:account)
      stale = Account.find(account.id)
      expect(stale.deletion_request).to be_nil

      with_standalone_writer do
        described_class.suspend!(account)
        described_class.restore!(stale)
      end

      expect(account.reload).to have_attributes(suspended_at: nil, suspension_origin: nil, deletion_request: nil)
    end

    it 'leaves a separate deletion marker intact when clearing a suspension' do
      account = Fabricate(:account)
      with_standalone_writer do
        described_class.request_deletion!(account)
        described_class.suspend!(account)
        requested_at = account.requested_deletion_at

        described_class.restore!(account)

        expect(account.reload).to have_attributes(requested_deletion_at: requested_at, suspended_at: nil, deletion_request: nil)
      end
    end

    it 'commits the suspension when a concurrent insert wins the canonical email block' do
      account = Fabricate(:user, email: 'shared+first@example.org').account
      other = Fabricate(:user, email: 'shared+second@example.org').account
      allow(CanonicalEmailBlocks::Queries::Insert).to receive(:call).and_wrap_original do |insert, db, **binds|
        if binds[:reference_account_id] == account.id
          on_separate_database_connection(ApplicationRecord) do
            CanonicalEmailBlock.create!(reference_account: other, email: other.user_email)
          end
        end
        insert.call(db, **binds)
      end

      with_standalone_writer { described_class.suspend!(account) }

      expect(account.reload).to be_suspended_locally
      expect(account.deletion_request).to be_present
      expect(CanonicalEmailBlock.matching_email(account.user_email).sole.reference_account_id).to eq(other.id)
    end
  end

  describe '.request_deletion!' do
    it 'retains the original grace-period request when the deletion mark is repeated' do
      account = Fabricate(:account)
      expect(account.deletion_request).to be_nil

      described_class.request_deletion!(account)
      request = account.deletion_request

      expect { described_class.request_deletion!(account, date: 1.minute.from_now) }
        .not_to change { AccountDeletionRequest.oldest_first(limit: 100).map(&:id) }
      expect(account.reload.deletion_request).to eq(request)
    end

    it 'does not disconnect streams when the account update fails', :clean_committed_records, use_transactional_tests: false do
      account = Fabricate(:account)
      account.username = ''
      allow(redis).to receive(:publish)

      expect { described_class.request_deletion!(account) }.to raise_error(Mastodon::Persistence::RecordInvalid)

      expect(account.reload).to have_attributes(requested_deletion_at: nil, deletion_request: nil)
      expect(redis).not_to have_received(:publish).with("timeline:system:#{account.id}", anything)
    end
  end
end
