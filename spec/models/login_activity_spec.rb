# frozen_string_literal: true

require 'rails_helper'

RSpec.describe LoginActivity do
  it_behaves_like 'BrowserDetection'

  describe 'Validation and persistence' do
    it 'does not persist an attempt without an owner or a supported authentication method' do
      user = Fabricate(:user)
      missing_owner = Fabricate.build(:login_activity, user: nil)
      unknown_method = Fabricate.build(:login_activity, user:, authentication_method: :not_an_auth_method)

      expect { missing_owner.save! }.to raise_error(Mastodon::Persistence::RecordInvalid)
      expect { unknown_method.save! }.to raise_error(Mastodon::Persistence::RecordInvalid)
      expect(described_class.count_for_user(user.id)).to eq(0)
    end

    it 'persists supported methods as strings for the actual owner' do
      user = Fabricate(:user)
      attempt = Fabricate(:login_activity, user:, authentication_method: :webauthn)

      expect(attempt.reload).to be_webauthn
      expect(attempt.authentication_method).to eq('webauthn')
      expect(attempt.user).to eq(user)
    end
  end

  describe '.recent_page_for' do
    it 'orders by attempt ID, paginates in SQL, and counts only entries belonging to the owner', :aggregate_failures do
      user = Fabricate(:user)
      first = Fabricate(:login_activity, user:, created_at: 1.day.ago)
      second = Fabricate(:login_activity, user:, created_at: 2.days.ago, success: false)
      Fabricate(:login_activity)

      first_page = described_class.recent_page_for(user.id, page: 1, limit: 1)
      second_page = described_class.recent_page_for(user.id, page: 2, limit: 1)
      beyond_end = described_class.recent_page_for(user.id, page: 3, limit: 1)

      expect(first_page.to_a).to eq([second])
      expect(second_page.to_a).to eq([first])
      expect(beyond_end).to be_empty
      expect(beyond_end.total_count).to eq(2)
    end
  end

  describe '.record_attempt' do
    it 'records the reported outcome and increments only the outcome count for its owner', :aggregate_failures do
      user = Fabricate(:user)
      Fabricate(:login_activity, success: false)

      attempt = described_class.record_attempt(user_id: user.id, authentication_method: :otp, success: false, ip: '192.168.0.5', user_agent: 'test', failure_reason: :invalid_otp)

      expect(described_class.recent_page_for(user.id, page: 1).first)
        .to eq(attempt)
        .and have_attributes(authentication_method: 'otp', success: false, failure_reason: 'invalid_otp')
      expect(described_class.count_for_outcome(user.id, success: false)).to eq(1)
      expect(described_class.count_for_outcome(user.id, success: true)).to eq(0)
    end
  end
end
