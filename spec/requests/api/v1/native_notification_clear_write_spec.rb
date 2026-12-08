# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Notification clear write', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:notifications'

  around do |example|
    DatabaseCleaner.cleaning { example.run }
  ensure
    Rails.application.load_seed
    Setting.registrations_mode = 'open'
  end

  before { Setting.registrations_mode = 'open' }

  let(:write_headers) { headers.merge('X-Qsql-Write' => '1') }

  [false, true].each do |native|
    it "clears only owned notifications without reconciling requests with native=#{native}", :aggregate_failures do
      sender = Fabricate(:remote_account, suspended: true)
      status = Fabricate(:status, account: sender)
      Fabricate(:notification, account: user.account, activity: status, type: :mention, filtered: true)
      Fabricate(:notification, account: user.account)
      foreign = Fabricate(:notification)
      pending = NotificationRequest.create!(account: user.account, from_account: sender, last_status: status)

      2.times do
        events = ClimateControl.modify(QSQL_WRITE_EXPERIMENT: (native ? '1' : nil)) do
          capture_notifications(/\A(?:native\.write_spike|sql\.qsql)\z/) { post '/api/v1/notifications/clear', headers: write_headers }
        end
        expect(events.filter_map { |event| event.payload[:label] }).to eq(native ? ['NativeNotificationClearQueries::DeleteAll'] : [])
        expect(events.select { |event| event.name == 'native.write_spike' }.map(&:payload)).to eq(native ? [{ endpoint: :notification_clear, path: :native, reason: :supported }] : [])
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq({})
      end

      expect(user.account.notifications).to be_empty
      expect(Notification.exists?(foreign.id)).to be(true)
      expect(pending.reload.notifications_count).to eq(1)
    end
  end
end
