# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Invite do
  it_behaves_like 'Expireable', -> { InviteFilter.new(expired: true).results }

  describe 'Associations' do
    it 'loads the issuing user and lists the invite for that owner' do
      invite = Fabricate(:invite)
      owner = invite.user
      expect(described_class.find(invite.id).user).to eq(owner)
      expect(described_class.for_owner(owner.id)).to include(invite)
    end

    it 'allows multiple registrations on the same invite without replacing its issuer' do
      invite = Fabricate(:invite)
      registrations = Array.new(2) { Fabricate(:user, invite:) }
      expect(registrations.map { |user| user.reload.invite }).to eq([invite, invite])
      expect(described_class.find(invite.id).uses).to eq(2)
      expect(invite.uses).to eq(2)
      expect(registrations).not_to include(invite.user)
    end
  end

  describe 'Validations' do
    it { is_expected.to validate_length_of(:comment).is_at_most(described_class::COMMENT_SIZE_LIMIT) }
  end

  describe 'Admin invite filtering' do
    context 'with the available filter' do
      let!(:no_expires) { Fabricate :invite, expires_at: nil }
      let!(:past_expires) { Fabricate :invite, expires_at: 2.days.ago }
      let!(:future_expires) { Fabricate :invite, expires_at: 2.days.from_now }

      it 'returns future and non-expiring records' do
        expect(InviteFilter.new(available: true).results)
          .to include(no_expires, future_expires)
          .and not_include(past_expires)
      end
    end
  end

  describe '#valid_for_use?' do
    it 'returns true when there are no limitations' do
      invite = Fabricate(:invite, max_uses: nil, expires_at: nil)
      expect(invite.valid_for_use?).to be true
    end

    it 'returns true when not expired' do
      invite = Fabricate(:invite, max_uses: nil, expires_at: 1.hour.from_now)
      expect(invite.valid_for_use?).to be true
    end

    it 'returns false when expired' do
      invite = Fabricate(:invite, max_uses: nil, expires_at: 1.hour.ago)
      expect(invite.valid_for_use?).to be false
    end

    it 'returns true when uses still available' do
      invite = Fabricate(:invite, max_uses: 250, uses: 249, expires_at: nil)
      expect(invite.valid_for_use?).to be true
    end

    it 'returns false when maximum uses reached' do
      invite = Fabricate(:invite, max_uses: 250, uses: 250, expires_at: nil)
      expect(invite.valid_for_use?).to be false
    end

    it 'returns false when invite creator has been disabled' do
      invite = Fabricate(:invite, max_uses: nil, expires_at: nil)
      AccountLifecycle::Availability.suspend!(invite.user.account)
      expect(invite.valid_for_use?).to be false
    end
  end

  describe 'Setting the invite code' do
    context 'when creating a new record' do
      it 'sets a code value' do
        user = Fabricate(:user)
        invite = described_class.create_for_user(user, max_uses: nil, expires_at: nil)

        expect(invite.code).to be_present
        expect(described_class.find(invite.id).code).to eq(invite.code)
      end
    end

    context 'when expiring a record' do
      subject { Fabricate :invite }

      it 'does not change the code value' do
        expect { subject.expire! }.to not_change { described_class.find(subject.id).code }
        expect(subject.expired?).to be true
      end
    end
  end
end
