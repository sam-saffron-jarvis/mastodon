# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Notification request pagination' do
  include_context 'with API authentication', oauth_scopes: 'read:notifications'

  let(:path) { '/api/v1/notifications/requests' }

  it 'returns only the owner’s eligible requests and uses exclusive cursor links', :aggregate_failures do
    older = Fabricate(:notification_request, account: user.account)
    newer = Fabricate(:notification_request, account: user.account)
    Fabricate(:notification_request, account: user.account, from_account: Fabricate(:remote_account, suspended: true))
    Fabricate(:notification_request, account: user.account, from_account: Fabricate(:remote_account, requested_deletion: true))
    Fabricate(:notification_request)

    get path, headers: headers, params: { since_id: older.id, limit: 1, unused: '1' }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq([newer.id.to_s])
    expect(response.headers['Link']).to include("max_id=#{newer.id}", "min_id=#{newer.id}")

    get path, headers: headers, params: { max_id: newer.id, limit: 2 }

    expect(response.parsed_body.pluck(:id)).to eq([older.id.to_s])
    expect(response.headers['Link']).not_to include('rel="next"')
  end

  it 'takes the nearest requests after min_id and returns them newest first', :aggregate_failures do
    anchor, first, second, _latest = Fabricate.times(4, :notification_request, account: user.account).sort_by(&:id)

    get path, headers: headers, params: { min_id: anchor.id, since_id: second.id, limit: 2 }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq([second.id.to_s, first.id.to_s])
    expect(response.headers['Link']).to include("max_id=#{first.id}", "min_id=#{second.id}")
  end

  it 'returns nil for the status after it is deleted and still serializes the sender', :aggregate_failures do
    pending = Fabricate(:notification_request, account: user.account)
    pending.last_status.destroy!

    get path, headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to match([a_hash_including(id: pending.id.to_s, last_status: nil, account: a_hash_including(id: pending.from_account_id.to_s))])
  end
end
