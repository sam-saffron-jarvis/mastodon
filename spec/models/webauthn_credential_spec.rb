# frozen_string_literal: true

require 'rails_helper'

RSpec.describe WebauthnCredential do
  describe 'Validations' do
    subject { Fabricate.build :webauthn_credential }

    it { is_expected.to validate_presence_of(:external_id, :nickname, :public_key, :sign_count) }

    it { is_expected.to validate_uniqueness_of(:external_id) }
    it { is_expected.to validate_uniqueness_of(:nickname).scoped_to(:user_id) }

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
end
