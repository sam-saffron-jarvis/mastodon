# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native admin account details' do
  include_context 'with API authentication', user_fabricator: :admin_user, oauth_scopes: 'admin:read:accounts'

  def read(id, native: false)
    dispatch = []
    request_headers = headers.merge('Accept' => 'application/json')
    request_headers['X-Qsql-Native'] = '1' if native
    ActiveSupport::Notifications.subscribed(->(*, payload) { dispatch << payload.values_at(:endpoint, :path) }, 'native.web_client_read') do
      get "/api/v1/admin/accounts/#{id}", headers: request_headers
    end
    [response.status, response.body, response.headers.slice('Link', 'Content-Type', 'Cache-Control', 'Vary'), dispatch]
  end

  it 'keeps the stock renderer and missing-record handling for local and remote accounts', :aggregate_failures do
    role = Fabricate(:user_role, highlighted: true)
    local = Fabricate(:user, role:, sign_up_ip: '2001:db8::1234').account
    User.write { |db| UserInviteRequest.record_for_registration!(db, user_id: local.user.id, text: 'Résumé 🍄') }
    remote = Fabricate(:account, domain: 'remote.example')
    { local.id => 200, remote.id => 200, -1 => 404 }.each do |id, status|
      stock = read(id)
      expect(stock.first).to eq(status)
      expect(read(id, native: true)).to eq(stock.first(3) + [[[:admin_accounts_show, :native]]])
    end
  end

  it 'does not select credentials into the native data projection', :aggregate_failures do
    target = Fabricate(:user)
    row = Qsql.with { |db| NativeAdminAccountQueries::Show.call(db, id: target.account_id) }
    expect(row.account_attributes).to_not have_key('private_key')
    expect(row.user_attributes.keys).to_not include('encrypted_password', 'reset_password_token', 'otp_secret', 'otp_backup_codes')
  end
end
