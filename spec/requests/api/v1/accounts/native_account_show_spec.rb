# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native account show' do
  let(:viewer) { Fabricate(:user).account }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: viewer.user.id, scopes: 'read:accounts') }

  def request_account(id, native: false)
    headers = { 'Authorization' => "Bearer #{token.token}" }
    headers['X-Qsql-Native'] = '1' if native
    get "/api/v1/accounts/#{id}", headers: headers
    [response.status, response.body, response.headers.values_at('Content-Type', 'Link', 'Cache-Control', 'Vary')]
  end

  it 'preserves account visibility and account bytes when the viewer follows selected local profiles' do
    rng = Random.new(818_041)
    local = Array.new(3) { Fabricate(:user, confirmed_at: Time.current).account }
    remote = Array.new(3) { Fabricate(:account, domain: 'peer.example') }
    pending = Fabricate(:user).tap { |user| user.update_column(:approved, false) }.account
    unconfirmed = Fabricate(:user).tap { |user| user.update_column(:confirmed_at, nil) }.account
    removed = Fabricate(:account, domain: 'gone.example', requested_deletion: true)
    all = local + remote
    all.sample(3, random: rng).each { |account| viewer.follow!(account) }
    fixtures = (all.map { |account| [account.id, 200] } + [[pending.id, 404], [unconfirmed.id, 404], [removed.id, 404], [1, 404]])
    fixtures.shuffle(random: rng).each do |id, status|
      stock = request_account(id)
      expect(stock.first).to eq(status)
      expect(request_account(id, native: true)).to eq(stock)
    end
  end

  it 'reads the target visibility in the same batch as the account row and settings' do
    target = viewer
    sql = []
    listener = ->(*, payload) { sql << payload[:label] }
    stock = request_account(target.id)
    ActiveSupport::Notifications.subscribed(listener, 'sql.qsql') do
      expect(request_account(target.id, native: true)).to eq(stock)
    end

    expect(sql).to include('NativeTimelineAccountQueries::ById', 'NativeTimelineAccountQueries::Settings')
    expect(sql).not_to include('NativePolledReadQueries::AccountById')
  end
end
