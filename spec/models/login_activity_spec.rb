# frozen_string_literal: true

require 'rails_helper'

RSpec.describe LoginActivity do
  it_behaves_like 'BrowserDetection'

  describe 'Associations' do
    it { is_expected.to belong_to(:user).required }
  end

  describe 'Validations' do
    subject { Fabricate.build :login_activity }

    it { is_expected.to define_enum_for(:authentication_method).backed_by_column_of_type(:string) }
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
      expect(described_class.count_for_user(user.id, success: false)).to eq(1)
      expect(described_class.count_for_user(user.id, success: true)).to eq(0)
    end
  end
end
