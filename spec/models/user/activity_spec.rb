# frozen_string_literal: true

require 'rails_helper'

RSpec.describe User::Activity do
  before { stub_const 'User::Activity::ACTIVE_DURATION', 7.days }

  describe 'Sign-in scans' do
    let!(:recent_sign_in_user) { Fabricate(:user, current_sign_in_at: 2.days.ago) }
    let!(:no_recent_sign_in_user) { Fabricate(:user, current_sign_in_at: 10.days.ago) }

    describe '.each_recent_sign_in' do
      it 'returns users who have signed in during the recent period' do
        expect(User.each_recent_sign_in.to_a)
          .to contain_exactly(recent_sign_in_user)
      end
    end

    describe '.each_earlier_sign_in' do
      it 'returns users who have not signed in during the recent period' do
        expect(User.each_earlier_sign_in.to_a)
          .to contain_exactly(no_recent_sign_in_user)
      end
    end
  end

  describe '#signed_in_recently?' do
    subject { Fabricate.build :user, current_sign_in_at: }

    context 'when current_sign_in_at is nil' do
      let(:current_sign_in_at) { nil }

      it { is_expected.to_not be_signed_in_recently }
    end

    context 'when current_sign_in_at is before the threshold' do
      let(:current_sign_in_at) { 10.days.ago }

      it { is_expected.to_not be_signed_in_recently }
    end

    context 'when current_sign_in_at is after the threshold' do
      let(:current_sign_in_at) { 2.days.ago }

      it { is_expected.to be_signed_in_recently }
    end
  end
end
