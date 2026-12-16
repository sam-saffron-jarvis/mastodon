# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Identity do
  describe '.find_for_omniauth' do
    let(:auth) { Fabricate.build(:identity) }

    it 'creates the requested provider identity when it does not exist' do
      expect(described_class.find_for_omniauth(auth))
        .to be_persisted
        .and have_attributes(uid: auth.uid, provider: auth.provider)
    end

    it 'returns the already linked identity for the same provider and UID' do
      identity = Fabricate(:identity, provider: auth.provider, uid: auth.uid, user: Fabricate(:user))
      Fabricate(:identity, provider: "other-#{auth.provider}", uid: auth.uid)

      expect { expect(described_class.find_for_omniauth(auth)).to eq(identity) }
        .not_to change(described_class, :count)
    end
  end

  describe '.provider_linked?' do
    it 'checks the specified provider for only the owning user' do
      identity = Fabricate(:identity, user: Fabricate(:user))
      unrelated = Fabricate(:user)

      expect(described_class.provider_linked?(user_id: identity.user_id, provider: identity.provider)).to be true
      expect(described_class.provider_linked?(user_id: unrelated.id, provider: identity.provider)).to be false
      expect(described_class.provider_linked?(user_id: identity.user_id, provider: 'wrong-provider')).to be false
    end
  end


  describe 'uniqueness and linking' do
    it 'rejects a duplicate provider identity' do
      existing = Fabricate(:identity, provider: 'cas', uid: 'duplicate')
      duplicate = described_class.new(provider: existing.provider, uid: existing.uid)

      expect(duplicate).not_to be_valid
      expect(duplicate.errors.of_kind?(:uid, :taken)).to be true
    end

    it 'links an unassigned identity once and refuses to reassign it' do
      identity = Fabricate(:identity, user: nil, provider: 'cas', uid: 'link-me')
      first = Fabricate(:user)
      second = Fabricate(:user)

      described_class.link_user(identity, first)
      expect(described_class.find(identity.id).user_id).to eq(first.id)
      expect { described_class.link_user(identity, second) }.to raise_error(Mastodon::Persistence::RecordInvalid)
      expect(described_class.find(identity.id).user_id).to eq(first.id)
    end
  end
end
