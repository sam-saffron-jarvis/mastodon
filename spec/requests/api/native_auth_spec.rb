# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native API authentication' do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { Fabricate(:user) }
  let(:application) { Fabricate(:application) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, application:, scopes: 'read:statuses') }

  def request_with_auth(path, token, native: false, headers: {})
    headers = { 'Accept' => 'application/json', 'Authorization' => "Bearer #{token.token}" }.merge(headers)
    headers['X-Qsql-Native-Auth'] = '1' if native
    events = []
    observer = ->(*args) { events << args.last.fetch(:path) }
    ActiveSupport::Notifications.subscribed(observer, 'native.api_auth') { get path, headers: }
    [response.status, response.body, response.headers.slice('Link', 'WWW-Authenticate', 'Cache-Control'), events]
  end

  it 'preloads the bearer owner and its explicit 2FA role without changing authorization' do
    role = Fabricate(:user_role, require_2fa: true)
    user.update_column(:role_id, role.id)
    path = '/api/v1/timelines/home'
    stock = request_with_auth(path, token)
    native = request_with_auth(path, token, native: true)
    expect(stock.first).to eq(403)
    expect(native).to eq(stock.first(3) + [[:native]])

    Fabricate(:webauthn_credential, user_id: user.id)
    stock = request_with_auth(path, token)
    native = request_with_auth(path, token, native: true)
    expect(stock.first).to eq(200)
    expect(native).to eq(stock.first(3) + [[:native]])
  end

  it 'uses the existing application serializer for ownerless credentials' do
    token.update!(resource_owner_id: nil)
    path = '/api/v1/apps/verify_credentials'
    stock = request_with_auth(path, token)
    native = request_with_auth(path, token, native: true)
    expect(stock.first).to eq(200)
    expect(native).to eq(stock.first(3) + [[:native]])
  end

  it 'cannot turn an ambiguous credential into a native login' do
    path = "/api/v1/timelines/home?#{URI.encode_www_form(access_token: token.token)}"
    stock = request_with_auth(path, token)
    native = request_with_auth(path, token, native: true)
    expect(stock.first).to eq(401)
    expect(native).to eq(stock.first(3) + [[:fallback]])
  end

  it 'tracks an expired token only after the strict daily cutoff, even though authorization fails' do
    now = Time.current.change(usec: 0)
    travel_to(now) do
      token.update!(created_at: 1.hour.ago, expires_in: 60, last_used_at: 24.hours.ago, last_used_ip: '192.0.2.10')
      path = '/api/v1/timelines/home'
      [false, true].each do |native|
        frozen_time, ip = token.reload.attributes.values_at('last_used_at', 'last_used_ip')
        expect(request_with_auth(path, token, native:, headers: { 'REMOTE_ADDR' => '192.0.2.20' }).first).to eq(401)
        expect(token.reload.attributes.values_at('last_used_at', 'last_used_ip')).to eq([frozen_time, ip])
      end
      travel(1.second)
      expect(request_with_auth(path, token, native: true, headers: { 'REMOTE_ADDR' => '192.0.2.20' }).first).to eq(401)
      expect(token.reload.last_used_at).to eq(Time.current)
      expect(token.last_used_ip.to_s).to eq('192.0.2.20')
    end
  end
end
