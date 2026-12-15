# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Notification request show' do
  include_context 'with API authentication', oauth_scopes: 'read:notifications'

  it 'renders the owned request with the established serializer', :aggregate_failures do
    record = Fabricate(:notification_request, account: user.account)

    show_request(record)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: record.id.to_s, account: a_hash_including(id: record.from_account_id.to_s), last_status: a_hash_including(id: record.last_status_id.to_s))
  end

  it 'keeps a foreign request hidden', :aggregate_failures do
    record = Fabricate(:notification_request)

    show_request(record)

    expect(response).to have_http_status(:not_found)
  end

  it 'retains direct access to an owned request after its sender is suspended', :aggregate_failures do
    record = Fabricate(:notification_request, account: user.account, from_account: Fabricate(:remote_account, suspended: true))

    show_request(record)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: record.id.to_s)
  end

  def show_request(record)
    url = "/api/v1/notifications/requests/#{record.id}"
    get url, headers: headers
  end
end
