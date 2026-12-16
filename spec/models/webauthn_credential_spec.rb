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
      expect { UserSecurity::SecurityKeys.verify_assertion(own.user_id, assertion(other, 1), challenge: nil) }
        .to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(described_class.remove_owned(own.user_id, other.id.to_s)).to be_nil
      expect(described_class.find(other.id)).to eq(other)
      expect(Set[other]).to include(described_class.find(other.id))
    end
  end

  describe 'verification against the stored key and counter' do
    it 'rejects a verification made against a superseded counter', :aggregate_failures do
      credential = Fabricate(:webauthn_credential, sign_count: 5)
      verified = assertion(credential, 6)
      allow(verified).to receive(:verify).with('challenge', public_key: credential.public_key, sign_count: 5) do
        expect(UserSecurity::SecurityKeys.verify_assertion(credential.user_id, assertion(credential, 7), challenge: 'other')).to be true
      end

      expect(UserSecurity::SecurityKeys.verify_assertion(credential.user_id, verified, challenge: 'challenge')).to be false
      expect(described_class.find(credential.id).sign_count).to eq(7)
    end

    it 'accepts a zero-counter authenticator but does not advance a removed key', :aggregate_failures do
      credential = Fabricate(:webauthn_credential, sign_count: 0)
      expect(UserSecurity::SecurityKeys.verify_assertion(credential.user_id, assertion(credential, 0), challenge: nil)).to be true
      verified = assertion(credential, 1)
      allow(verified).to receive(:verify) { described_class.remove_owned(credential.user_id, credential.id) }

      expect(UserSecurity::SecurityKeys.verify_assertion(credential.user_id, verified, challenge: nil)).to be false
      expect { described_class.find(credential.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
    end

    it 'leaves the counter unchanged if verification raises', :aggregate_failures do
      credential = Fabricate(:webauthn_credential, sign_count: 3)
      verified = assertion(credential, 4)
      allow(verified).to receive(:verify).and_raise(WebAuthn::Error)

      expect(UserSecurity::SecurityKeys.verify_assertion(credential.user_id, verified, challenge: nil)).to be false
      expect(described_class.find(credential.id).sign_count).to eq(3)
    end
  end

  def assertion(credential, count)
    instance_double(WebAuthn::PublicKeyCredentialWithAssertion, id: credential.external_id, sign_count: count, verify: true)
  end
end
