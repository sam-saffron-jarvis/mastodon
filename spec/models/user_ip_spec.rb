# frozen_string_literal: true

require 'rails_helper'

RSpec.describe UserIp do
  it 'hydrates only view columns while preserving a read-only record' do
    timestamp = Time.utc(2025, 1, 3, 5, 17, 43)
    entry = described_class.instantiate(user_id: '17', ip: '192.0.2.1', used_at: timestamp, projection_count: 3)

    expect(entry).to be_readonly
    expect(entry.attributes).to eq('user_id' => 17, 'ip' => '192.0.2.1', 'used_at' => timestamp)
  end

  describe 'Scopes' do
    describe '.by_latest_used' do
      let!(:user) { Fabricate :user, sign_up_ip: '192.168.0.1', created_at: 15.days.ago }
      let!(:other_user) { Fabricate :user, sign_up_ip: '10.0.10.0', created_at: 10.days.ago }

      it 'returns records ordered by most recent usage' do
        expect(described_class.by_latest_used)
          .to eq([other_user.ips.last, user.ips.last])
      end
    end

    describe '.contained_by' do
      let!(:user) { Fabricate :user, sign_up_ip: '192.168.0.1' }
      let!(:other_user) { Fabricate :user, sign_up_ip: '10.0.10.0' }

      it 'returns records ordered by rank' do
        expect(described_class.contained_by('192.168.0.0/24'))
          .to include(user.ips.last)
          .and not_include(other_user.ips.last)
      end
    end
  end

  describe '.recent_for_user' do
    it 'orders distinct IPs by their latest use without including other users' do
      user = Fabricate(:user, sign_up_ip: '192.168.1.2', created_at: 10.days.ago)
      Fabricate(:login_activity, user:, ip: '192.168.1.2', created_at: 1.day.ago)
      Fabricate(:login_activity, user:, ip: '192.168.2.2', created_at: 2.days.ago)
      Fabricate(:login_activity, ip: '192.168.3.2', created_at: 1.hour.ago)

      expect(described_class.recent_for_user(user.id).map { |record| IPAddr.new(record.ip).to_s })
        .to eq(%w(192.168.1.2 192.168.2.2))
    end
  end
end
