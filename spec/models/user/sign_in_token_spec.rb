# frozen_string_literal: true

require 'rails_helper'

RSpec.describe UserSecurity::SignInChallenge do
  describe '.verify_and_clear!' do
    subject { Fabricate(:user) }

    before do
      described_class.prepare(subject)
      subject.save!
    end

    context 'when the token is random' do
      let(:token) { Devise.friendly_token(6) }

      it { expect(described_class.verify_and_clear!(subject, token)).to be false }
    end

    context 'when the token is the same' do
      let(:token) { subject.sign_in_token }

      it 'clears the token and timestamp after accepting the proof', :aggregate_failures do
        expect(described_class.verify_and_clear!(subject, token)).to be true
        expect(subject.reload).to have_attributes(sign_in_token: nil, sign_in_token_sent_at: nil)
      end
    end

    it 'accepts an issued proof only once when two snapshots hold it', :aggregate_failures do
      stale = User.find(subject.id)
      token = stale.sign_in_token

      expect(described_class.verify_and_clear!(subject, token)).to be true
      expect(described_class.verify_and_clear!(stale, token)).to be false
    end

    it 'leaves a replacement challenge in place even with the same update timestamp', :aggregate_failures do
      stale = User.find(subject.id)
      replacement = 'replacement'
      subject.update_column(:sign_in_token, replacement)

      expect(described_class.verify_and_clear!(stale, stale.sign_in_token)).to be false
      expect(subject.reload.sign_in_token).to eq(replacement)
    end

    it 'rejects an expired token without clearing it', :aggregate_failures do
      token = subject.sign_in_token
      subject.sign_in_token_sent_at = 5.minutes.ago - 1.second
      subject.save!

      expect(described_class.verify_and_clear!(subject, token)).to be false
      expect(subject.reload.sign_in_token).to eq(token)
    end
  end

  describe '.required?' do
    subject { Fabricate(:user, current_sign_in_at:) }

    context 'when current_sign_in_at is nil' do
      let(:current_sign_in_at) { nil }

      it { expect(described_class.required?(subject)).to be false }
    end

    context 'when current_sign_in_at is before the threshold' do
      let(:current_sign_in_at) { 80.days.ago }

      it { expect(described_class.required?(subject)).to be false }
    end

    context 'when current_sign_in_at is after the threshold' do
      let(:current_sign_in_at) { 91.days.ago }

      it { expect(described_class.required?(subject)).to be true }
    end

    context 'when the user is external' do
      subject { Fabricate.build(:user, password: nil, current_sign_in_at: 7.months.ago) }

      before { subject.save!(validate: false) }

      it { expect(described_class.required?(subject)).to be false }
    end

    context 'when the otp is required for login' do
      subject { Fabricate(:user, otp_required_for_login: true, current_sign_in_at: 7.months.ago) }

      it { expect(described_class.required?(subject)).to be false }
    end
  end

  describe '.prepare' do
    subject { Fabricate(:user) }

    before { described_class.prepare(subject) }

    it 'generates a new sign in token' do
      expect(subject.sign_in_token).to_not be_nil
      expect(subject.sign_in_token_sent_at).to_not be_nil
    end
  end

  describe '.disable!' do
    subject { Fabricate(:user, current_sign_in_at: 95.days.ago) }

    before { described_class.disable!(subject) }

    it { expect(described_class.required?(subject)).to be false }
  end
end
