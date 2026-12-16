# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Follow do
  describe 'relationship endpoints' do
    it 'requires a source account' do
      edge = described_class.new(target_account: Fabricate(:account))
      expect(edge).not_to be_valid
      expect(edge.errors[:account]).not_to be_empty
    end

    it 'requires a target account' do
      edge = described_class.new(account: Fabricate(:account))
      expect(edge).not_to be_valid
      expect(edge.errors[:target_account]).not_to be_empty
    end

    it 'does not expose an earlier account after changing the endpoint id' do
      edge = described_class.new(account: Fabricate(:account), target_account: Fabricate(:account))
      replacement = Fabricate(:account)
      edge.target_account_id = replacement.id
      expect(edge.target_account).to eq(replacement)
    end
  end

  describe 'persisted option changes' do
    it 'writes modified languages in place without resetting untouched options', :aggregate_failures do
      edge = Fabricate(:follow, languages: ['en'], notify: false)
      original_timestamp = edge.updated_at
      edit = described_class.find(edge.id)
      edge.update!(notify: true)
      after_options_change = 1.minute.from_now.floor(6)

      travel_to(after_options_change, with_usec: true) do
        edit.languages << 'fr'
        expect(edit).to be_changed
        expect(edit.changes).to eq('languages' => [%w(en), %w(en fr)])
        expect(Relationships::Follows::Queries::UpdateAll).to receive(:call).with(anything, hash_including(changed: %w(languages updated_at))).once.and_call_original
        edit.save!
      end

      expect(edit).not_to be_changed
      expect(edit.reload).to have_attributes(languages: %w(en fr), notify: true, updated_at: after_options_change)
      expect(edit.updated_at).to be > original_timestamp
    end
  end

  describe 'Validations' do
    subject { Fabricate.build :follow, rate_limit: true }

    let(:account) { Fabricate(:account) }

    context 'when account follows too many people' do
      before { account.update(following_count: FollowLimitValidator::LIMIT) }

      it { is_expected.to_not allow_value(account).for(:account).against(:base) }
    end

    context 'when account is on brink of following too many people' do
      before { account.update(following_count: FollowLimitValidator::LIMIT - 1) }

      it { is_expected.to allow_value(account).for(:account).against(:base) }
    end
  end

  describe 'federated following pages' do
    it 'uses newest follow edges first and excludes only the supplied targets', :aggregate_failures do
      owner = Fabricate(:account)
      older = Fabricate(:follow, account: owner)
      newer = Fabricate(:follow, account: owner)
      Fabricate(:follow)

      audience = Relationships::Follows::Audience
      expect(audience.federation_following_page(owner.id, number: 1, limit: 2)).to eq([newer.target_account_id, older.target_account_id])
      expect(audience.federation_following_page(owner.id, number: 1, limit: 2, excluded_ids: [newer.target_account_id])).to eq([older.target_account_id])
    end
  end

  describe 'federation URI ownership' do
    it 'does not return an edge for a different owner or direction', :aggregate_failures do
      edge = Fabricate(:follow, uri: 'https://example.test/follows/1')

      expect(described_class.find_outgoing_by_uri(edge.account_id, edge.uri)).to eq(edge)
      expect(described_class.find_incoming_by_uri(edge.target_account_id, edge.uri)).to eq(edge)
      expect(described_class.find_incoming_by_uri(edge.account_id, edge.uri)).to be_nil
      expect(described_class.find_outgoing_by_uri(edge.target_account_id, edge.uri)).to be_nil
    end
  end

  describe 'revoke_request!' do
    let(:follow)         { Fabricate(:follow, account: account, target_account: target_account) }
    let(:account)        { Fabricate(:account) }
    let(:target_account) { Fabricate(:account) }

    it 'revokes the follow relation' do
      follow.revoke_request!
      expect(account.following?(target_account)).to be false
    end

    it 'creates a follow request' do
      follow.revoke_request!
      expect(account.requested?(target_account)).to be true
    end
  end

  describe '#local?' do
    it { is_expected.to_not be_local }
  end

  describe 'Callbacks' do
    describe 'Setting a URI' do
      context 'when URI exists' do
        subject { Fabricate.build :follow, uri: 'https://uri/value' }

        it 'does not change' do
          expect { subject.save }
            .to not_change(subject, :uri)
        end
      end

      context 'when URI is blank' do
        subject { Fabricate.build :follow, uri: nil }

        it 'populates the value' do
          expect { subject.save }
            .to change(subject, :uri).to(be_present)
        end
      end
    end

    describe 'Maintaining counters' do
      subject { Fabricate.build :follow, account:, target_account: }

      let(:account) { Fabricate :account }
      let(:target_account) { Fabricate :account }

      before do
        account.account_stat.update following_count: 123
        target_account.account_stat.update followers_count: 123
      end

      describe 'saving the follow' do
        it 'increments counters' do
          expect { subject.save }
            .to change(account, :following_count).by(1)
            .and(change(target_account, :followers_count).by(1))
        end
      end

      describe 'destroying the follow' do
        before { subject.save! }

        it 'decrements counters only when it removes a persisted follow' do
          expect { subject.destroy }
            .to change(account, :following_count).by(-1)
            .and(change(target_account, :followers_count).by(-1))

          expect { subject.destroy }
            .to not_change(account, :following_count)
            .and(not_change(target_account, :followers_count))
        end
      end
    end
  end
end
