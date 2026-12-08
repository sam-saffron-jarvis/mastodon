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
      put path, headers: write_headers, as: :json, params:
    end
  end

  def capture_policy_events(&block)
    capture_notifications(/\A(?:native\.write_spike|sql\.qsql)\z/, &block)
  end

  invalid_enum_values = ['invalid', '1', 3]

  [false, true].each do |native|
    it "changes permitted fields and retains the summary with native=#{native}", :aggregate_failures do
      policy = NotificationPolicy.create!(account: user.account, for_new_accounts: :filter, for_bots: :filter)
      foreign = Fabricate(:account)
      requests = [
        { account_id: user.account_id, from_account_id: Fabricate(:remote_account).id, notifications_count: 7 },
        { account_id: user.account_id, from_account_id: Fabricate(:remote_account, suspended: true).id, notifications_count: 30 },
        { account_id: foreign.id, from_account_id: Fabricate(:remote_account).id, notifications_count: 15 },
      ]
      NotificationRequest.insert_all!(requests)

      events = capture_policy_events do
        update_policy(native:, params: { for_bots: 'drop', for_private_mentions: 0, for_new_accounts: ['invalid'], account_id: foreign.id })
      end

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

    invalid_enum_values.each do |value|
      it "rejects #{value.inspect} through stock Rails with native=#{native}", :aggregate_failures do
        policy = NotificationPolicy.create!(account: user.account)
        events = capture_policy_events do
          expect { update_policy(native:, params: { for_bots: value }) }.to raise_error(ArgumentError, "'#{value}' is not a valid for_bots")
        end

        expect(events.map(&:payload)).to eq(native ? [{ endpoint: :notification_policy_update, path: :stock, reason: :unsupported_shape }] : [])
        expect(policy.reload.for_bots).to eq('accept')
      end
    end

    it "leaves blank enum values to the database constraint with native=#{native}", :aggregate_failures do
      policy = NotificationPolicy.create!(account: user.account)
      events = capture_policy_events do
        expect { update_policy(native:, params: { for_bots: '' }) }.to raise_error(ActiveRecord::NotNullViolation, /null value in column "for_bots"/)
      end

      expect(events.filter_map { |event| event.payload[:label] }).to eq(native ? %w(NativeNotificationPolicyQueries::Policy NativeNotificationPolicyQueries::Summary) : [])
      expect(policy.reload.for_bots).to eq('accept')
    end
  end
end
