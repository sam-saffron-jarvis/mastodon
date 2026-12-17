# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Notification policy write', use_transactional_tests: false, clean_committed_records: true do
  include NotificationFixtureHelpers

  include_context 'with API authentication', oauth_scopes: 'write:notifications'

  let(:path) { '/api/v2/notifications/policy' }

  def update_policy(params = {})
    put path, headers: headers, as: :json, params: params
  end

  it 'changes permitted fields for the bearer owner and retains the summary', :aggregate_failures do
    policy = NotificationPolicy.create!(account: user.account, for_new_accounts: :filter, for_bots: :filter)
    foreign = NotificationPolicy.create!(account: Fabricate(:account), for_bots: :filter)
    [
      { account_id: user.account_id, from_account_id: Fabricate(:remote_account).id, notifications_count: 7 },
      { account_id: user.account_id, from_account_id: Fabricate(:remote_account, suspended: true).id, notifications_count: 30 },
      { account_id: foreign.account_id, from_account_id: Fabricate(:remote_account).id, notifications_count: 15 },
    ].each { |request| seed_pending_request(**request) }

    update_policy(for_bots: 'drop', for_private_mentions: 0, for_new_accounts: ['invalid'], id: foreign.id, account_id: foreign.account_id)

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(for_bots: 'drop', for_private_mentions: 'accept', for_new_accounts: 'filter',
                                            summary: { pending_requests_count: 1, pending_notifications_count: 7 })
    expect(policy.reload).to have_attributes(for_bots: 'drop', for_private_mentions: 'accept', account_id: user.account_id)
    expect(foreign.reload).to have_attributes(for_bots: 'filter', for_private_mentions: 'filter')
  end

  it 'persists defaults when no policy exists and no fields were provided', :aggregate_failures do
    expect { update_policy }.to change { NotificationPolicy.find_by(account: user.account)&.for_bots }.from(nil).to('accept')

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(for_bots: 'accept', for_private_mentions: 'filter', summary: { pending_requests_count: 0, pending_notifications_count: 0 })
  end

  ['invalid', '1', 3].each do |value|
    it "rejects #{value.inspect} without applying other fields" do
      policy = NotificationPolicy.create!(account: user.account)

      expect { update_policy(for_not_following: 'drop', for_bots: value) }
        .to raise_error(ArgumentError, "'#{value}' is not a valid for_bots")
      expect(policy.reload).to have_attributes(for_bots: 'accept', for_not_following: 'accept')
    end
  end

  it 'rolls back the whole update if a blank enum violates the database constraint' do
    policy = NotificationPolicy.create!(account: user.account)

    expect { update_policy(for_not_following: 'drop', for_bots: '') }
      .to raise_error(Mastodon::Persistence::NotNullViolation, /null value in column "for_bots"/)
    expect(policy.reload).to have_attributes(for_bots: 'accept', for_not_following: 'accept')
  end

  context 'with a read-only token' do
    let(:scopes) { 'read:notifications' }

    it 'does not create a policy', :aggregate_failures do
      expect { update_policy(for_bots: 'drop') }.not_to change { NotificationPolicy.find_by(account: user.account) }
      expect(response).to have_http_status(:forbidden)
    end
  end
end
