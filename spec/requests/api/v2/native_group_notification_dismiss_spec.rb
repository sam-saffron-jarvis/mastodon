# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'V2 notification dismissal' do
  include_context 'with API authentication', oauth_scopes: 'write:notifications'

  it 'dismisses an owned ungrouped notification and reconciles the sender', :aggregate_failures do
    sender = Fabricate(:account)
    status = Fabricate(:status, account: sender)
    notice = Fabricate(:notification, account: user.account, activity: status, type: :mention, filtered: true)
    pending = Fabricate(:notification_request, account: user.account, from_account: sender, last_status: status)

    dismiss("ungrouped-0#{notice.id}")

    expect(response).to have_http_status(:ok)
    expect(Notifications.exists?(notice.id)).to be(false)
    expect(NotificationRequests.exists?(pending.id)).to be(false)
  end

  it 'treats foreign and absent ungrouped IDs as successful no-ops', :aggregate_failures do
    notice = Fabricate(:notification)

    [notice.id, 9_223_372_036_854_775_808].each do |id|
      dismiss("ungrouped-#{id}")

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({})
    end
    expect(Notifications.exists?(notice.id)).to be(true)
  end

  it 'dismisses each row in the owner’s group without touching another group or owner', :aggregate_failures do
    key = 'follow-492001'
    owned = Fabricate.times(2, :notification, account: user.account, group_key: key)
    foreign = Fabricate(:notification, group_key: key)
    different_group = Fabricate(:notification, account: user.account, group_key: 'follow-492002')

    dismiss(key)

    expect(response).to have_http_status(:ok)
    expect(owned.map { |notification| Notifications.exists?(notification.id) }).to all(be(false))
    expect(Notifications.exists?(foreign.id)).to be(true)
    expect(Notifications.exists?(different_group.id)).to be(true)
  end

  def dismiss(key)
    post "/api/v2/notifications/#{key}/dismiss", headers: headers
  end
end
