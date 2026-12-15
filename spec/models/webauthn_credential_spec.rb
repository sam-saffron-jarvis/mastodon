# frozen_string_literal: true

require 'rails_helper'

RSpec.describe WebauthnCredential do
  describe 'Validations' do
    subject { Fabricate.build :webauthn_credential }

    it { is_expected.to validate_presence_of(:external_id, :nickname, :public_key, :sign_count) }

    it 'rejects an external ID already held by another user' do
      registered = Fabricate(:webauthn_credential)
      duplicate = Fabricate.build(:webauthn_credential, external_id: registered.external_id)

      expect(duplicate).to be_invalid
      expect(duplicate.errors.of_kind?(:external_id, :taken)).to be true
    end

    it 'enforces case-sensitive nickname uniqueness only for the owner' do
      registered = Fabricate(:webauthn_credential, nickname: 'Security Key')
      duplicate = Fabricate.build(:webauthn_credential, nickname: registered.nickname, user_id: registered.user_id)

      expect(duplicate).to be_invalid
      expect(duplicate.errors.of_kind?(:nickname, :taken)).to be true
      expect(Fabricate.build(:webauthn_credential, nickname: registered.nickname)).to be_valid
      expect(Fabricate.build(:webauthn_credential, nickname: 'security key', user_id: registered.user_id)).to be_valid
    end

    it { is_expected.to validate_numericality_of(:sign_count).only_integer.is_greater_than_or_equal_to(0).is_less_than(described_class::SIGN_COUNT_LIMIT) }
  end

  describe 'owner-scoped credential operations' do
    it 'excludes foreign credential IDs from options, verification and removal', :aggregate_failures do
      own = Fabricate(:webauthn_credential)
      other = Fabricate(:webauthn_credential)

      expect(described_class.allowed_ids_for(own.user_id)).to eq([own.external_id])
      expect { described_class.find_for_authentication!(own.user_id, other.external_id) }
        .to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(described_class.remove_owned(own.user_id, other.id.to_s)).to be_nil
      expect(other.reload).to eq(other)
    end
  end

  describe '#record_verified_use!' do
    it 'rejects a verification made against a superseded sign counter', :aggregate_failures do
      credential = Fabricate(:webauthn_credential, sign_count: 5)
      stale = described_class.find(credential.id)

      expect(credential.record_verified_use!(7)).to be true
      expect(stale.record_verified_use!(6)).to be false
      expect(stale.reload.sign_count).to eq(7)
    end

    it 'accepts a zero-counter authenticator without allowing a removed key to advance', :aggregate_failures do
      credential = Fabricate(:webauthn_credential, sign_count: 0)

      expect(credential.record_verified_use!(0)).to be true
      described_class.remove_owned(credential.user_id, credential.id)
      expect(credential.record_verified_use!(1)).to be false
    end
  end
end
