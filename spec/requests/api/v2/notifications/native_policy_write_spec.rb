# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Notification policy write', use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:notifications'

  around do |example|
    DatabaseCleaner.cleaning { example.run }
  ensure
    Rails.application.load_seed
    Setting.registrations_mode = 'open'
  end

  before { Setting.registrations_mode = 'open' }

  let(:write_headers) { headers.merge('X-Qsql-Write' => '1') }
  let(:path) { '/api/v2/notifications/policy' }

  def update_policy(native:, params: {})
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: (native ? '1' : nil)) do
      capture_notifications(/\A(?:native\.write_spike|sql\.qsql)\z/) { put path, headers: write_headers, as: :json, params: }
    end
  end

  [false, true].each do |native|
    it "changes permitted fields and retains the summary with native=#{native}", :aggregate_failures do
      policy = NotificationPolicy.create!(account: user.account, for_new_accounts: :filter, for_bots: :filter)
      foreign = Fabricate(:account)
      NotificationRequest.insert_all!([
                                        { account_id: user.account_id, from_account_id: Fabricate(:remote_account).id, notifications_count: 7 },
        { account_id: user.account_id, from_account_id: Fabricate(:remote_account, suspended: true).id, notifications_count: 30 },
        { account_id: foreign.id, from_account_id: Fabricate(:remote_account).id, notifications_count: 15 },
                                      ])

      events = update_policy(native:, params: { for_bots: 'drop', for_private_mentions: 0, account_id: foreign.id })

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to include(for_bots: 'drop', for_private_mentions: 'accept', for_new_accounts: 'filter',
                                              summary: { pending_requests_count: 1, pending_notifications_count: 7 })
      expect(events.filter_map { |event| event.payload[:label] }).to eq(native ? %w(NativeNotificationPolicyQueries::Policy NativeNotificationPolicyQueries::Summary) : [])
      expect(events.select { |event| event.name == 'native.write_spike' }.map(&:payload)).to eq(native ? [{ endpoint: :notification_policy_update, path: :native, reason: :supported }] : [])
      expect(policy.reload).to have_attributes(for_bots: 'drop', for_private_mentions: 'accept', account_id: user.account_id)
    end

    it "persists default values for an absent policy with native=#{native}", :aggregate_failures do
      expect { update_policy(native:) }.to change { NotificationPolicy.where(account: user.account).count }.from(0).to(1)

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to include(for_bots: 'accept', for_private_mentions: 'filter', summary: { pending_requests_count: 0, pending_notifications_count: 0 })
    end

    it "keeps Rails enum validation with native=#{native}", :aggregate_failures do
      policy = NotificationPolicy.create!(account: user.account)
      expect { update_policy(native:, params: { for_bots: 'invalid' }) }.to raise_error(ArgumentError, /not a valid for_bots/)
      expect(policy.reload.for_bots).to eq('accept')
    end
  end
end
