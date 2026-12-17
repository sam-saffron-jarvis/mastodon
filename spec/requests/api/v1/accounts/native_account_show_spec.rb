# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Account show visibility' do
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

  it 'does not perform a separate stat read for the projected account' do
    target = Fabricate(:user).account
    stat = Fabricate(:account_stat, account: target)
    events = capture_notifications('sql.qsql') { request_account(target.id) }

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(id: target.id.to_s, statuses_count: stat.statuses_count)
    labels = events.filter_map { |event| event.payload[:label] }
    expect(labels.count('AccountProfiles::Queries::Profile')).to eq(1)
    expect(labels.grep(/AccountStatQueries::ForAccount/)).to be_empty
  end
end
