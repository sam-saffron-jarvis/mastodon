# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Public account API profile' do
  include_context 'with API authentication', oauth_scopes: 'read:accounts'

  let(:account) { Fabricate(:account) }
  let(:path) { "/api/v1/accounts/#{account.id}" }

  def read_account(request_path = path, request_headers: {})
    get request_path, headers: { 'Accept' => 'application/json' }.merge(request_headers)
  end

  it 'serves the uncommitted profile with the same owner and role on both accepted request shapes', :aggregate_failures do
    role = Fabricate(:user_role, highlighted: true)
    target = Fabricate(:user, role:, settings_attributes: { noindex: true }).account
    target.update!(display_name: 'In this transaction')
    url = "/api/v1/accounts/#{target.id}"

    read_account(url)
    expect(response).to have_http_status(200)
    payload = response.parsed_body
    expect(payload).to include(display_name: target.display_name, noindex: true, roles: [include(id: role.id.to_s)])

    read_account("#{url}?format=json", request_headers: { 'X-Qsql-Native' => '1' })
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to eq(payload)
  end

  it 'returns the viewer-specific profile from one target projection without caching it publicly', :aggregate_failures do
    role = Fabricate(:user_role, highlighted: true)
    account.update!(locked: true, discoverable: true, note: 'Hello!', fields: [{ name: 'Profile', value: 'https://example.com' }])
    account.user.update!(role:, settings_attributes: { noindex: true })
    user.account.follow!(account)

    events = capture_notifications('sql.qsql') { read_account(request_headers: headers) }

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(noindex: true, feature_approval: include(current_user: 'automatic'), roles: [include(id: role.id.to_s)])
    expect(response.headers['Cache-Control']).not_to include('public')
    expect(events.count { |event| event.payload[:label] == 'AccountProfiles::Queries::Profile' }).to eq(1)
  end

  it 'keeps the public cache policy, the cached noindex default, and remote payloads', :aggregate_failures do
    Setting.noindex = true
    # Diverge the stored YAML from the existing cache snapshot without using
    # the normal setting writer, which intentionally refreshes the cache.
    ApplicationRecord.with_connection do |connection|
      connection.raw_connection.exec_params('UPDATE settings SET value = $1 WHERE var = $2', [false.to_yaml, 'noindex'])
    end
    remote = Fabricate(:remote_account)

    read_account
    expect(response).to have_http_status(200)
    expect(response.parsed_body[:noindex]).to be(true)
    expect(response.headers['Cache-Control']).to include('public')
    expect(response.headers['Vary']).to include('Authorization')

    read_account("/api/v1/accounts/#{remote.id}")
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(id: remote.id.to_s, acct: remote.acct)
    expect(response.parsed_body).not_to have_key(:noindex)
  end

  it 'does not expose deleted, unapproved, unconfirmed, and absent accounts' do
    deleted = Fabricate(:account, requested_deletion: true)
    unapproved = Fabricate(:account).tap { |target| target.user.update_column(:approved, false) }
    unconfirmed = Fabricate(:account).tap { |target| target.user.update_column(:confirmed_at, nil) }

    [deleted.id, unapproved.id, unconfirmed.id, 2**63 - 1].each do |id|
      read_account("/api/v1/accounts/#{id}")
      expect(response).to have_http_status(404)
    end
  end

  it 'redacts suspended profiles and serializes moved and invalidated handles', :aggregate_failures do
    suspended = Fabricate(:account, suspended: true, note: 'Redacted bio', display_name: 'Redacted name')
    moved = Fabricate(:account, moved_to_account: account)
    invalid = Fabricate(:remote_account).tap(&:invalidate_username!)

    read_account("/api/v1/accounts/#{suspended.id}")
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(suspended: true, display_name: '', note: '')

    read_account("/api/v1/accounts/#{moved.id}")
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(moved: include(id: account.id.to_s))

    read_account("/api/v1/accounts/#{invalid.id}")
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(invalid_handle: true, acct: "#{invalid.id}@handle.invalid")
  end

  it 'initializes Everyone when the local profile needs a role and there is none', :aggregate_failures do
    target = account
    everyone_id = UserRole::EVERYONE_ROLE_ID
    UserRole.delete(everyone_id)

    expect { read_account("/api/v1/accounts/#{target.id}") }.to change { UserRole.lookup(everyone_id).present? }.from(false).to(true)
    expect(response).to have_http_status(:ok)
  end

  it 'keeps path ownership with extra parameters and rejects IDs outside the database range', :aggregate_failures do
    other = Fabricate(:account)

    read_account("#{path}?id[]=#{other.id}&format=json&format=json", request_headers: { 'X-Qsql-Native' => '1' })
    expect(response).to have_http_status(200)
    expect(response.parsed_body[:id]).to eq(account.id.to_s)

    read_account("/api/v1/accounts/#{2**63}")
    expect(response).to have_http_status(404)
  end
end
