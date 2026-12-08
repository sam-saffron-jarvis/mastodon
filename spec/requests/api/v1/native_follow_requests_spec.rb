# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native follow requests index' do
  let(:user) { Fabricate(:user, account_attributes: { locked: true }) }
  let(:viewer) { user.account }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:follows') }

  def read_requests(params: {}, credential: token, native: false)
    headers = {}
    headers['Authorization'] = "Bearer #{credential.token}" if credential
    headers['X-Qsql-Native'] = '1' if native
    events = []
    observer = ->(*args) { events << args.last }
    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') do
      get '/api/v1/follow_requests', headers:, params:
    end
    [response.status, response.body, response.headers['Link'], events]
  end

  def expect_parity(stock, path: :native, reason: :supported, **)
    events = path ? [{ endpoint: :follow_requests, path:, reason: }] : []
    expect(stock.last).to be_empty
    expect(read_requests(native: true, **)).to eq(stock.first(3) + [events])
  end

  def expect_page(ids, params: {})
    stock = read_requests(params:)
    expect(stock.first).to eq(200)
    expect(JSON.parse(stock[1]).pluck('id')).to eq(ids.map(&:to_s))
    expect_parity(stock, params:)
  end

  def incoming(account)
    Fabricate(:follow_request, account:, target_account: viewer)
  end

  it 'returns the correct local and remote accounts and uses their incoming request IDs for Link', :aggregate_failures do
    role = Fabricate(:user_role, name: 'Reviewer', color: '#335577', highlighted: true)
    requester = Fabricate(:user, role:, account_attributes: { display_name: 'Local & ready', note: 'Visit https://example.org' })
    requester.update!(settings_attributes: { noindex: true })
    requester.account.account_stat.update!(statuses_count: 9)
    moved = Fabricate(:remote_account, username: 'new_handle')
    remote = Fabricate(:remote_account, username: 'old_handle', moved_to_account: moved, silenced: true)
    older = incoming(remote)
    newer = incoming(requester.account)
    Fabricate(:follow_request, account: requester.account)
    Fabricate(:follow_request, account: remote)

    stock = read_requests
    local_json, remote_json = JSON.parse(stock[1])
    expect(stock.first).to eq(200)
    expect(local_json).to include('id' => requester.account_id.to_s, 'noindex' => true, 'statuses_count' => 9, 'roles' => [{ 'id' => role.id.to_s, 'name' => role.name, 'color' => role.color }])
    expect(remote_json).to include('id' => remote.id.to_s, 'limited' => true, 'moved' => a_hash_including('id' => moved.id.to_s))
    expect_parity(stock)

    expect_page([requester.account_id, remote.id], params: { limit: 2 })
    expect(response).to include_pagination_headers(
      next: api_v1_follow_requests_url(limit: 2, max_id: older.id),
      prev: api_v1_follow_requests_url(limit: 2, since_id: newer.id)
    )
  end

  it 'matches a manually seeded cursor matrix, excluding suspended and deletion-requested accounts before limiting', :aggregate_failures do
    rng = Random.new(23_816)
    accounts = Fabricate.times(8, :account)
    requests = accounts.shuffle(random: rng).map { |account| incoming(account) }
    accounts[1].update_columns(suspended_at: Time.current)
    accounts[3].update_columns(requested_deletion_at: Time.current)
    hidden = accounts.values_at(1, 3).map(&:id)
    eligible = requests.reject { |row| hidden.include?(row.account_id) }.reverse
    cursors = [0, (2**63) - 1, *requests.map(&:id)]

    24.times do |iteration|
      limit = rng.rand(1..5)
      params = { limit: iteration.even? ? limit : -limit }
      %i(max_id since_id).each { |key| params[key] = cursors.sample(random: rng) if rng.rand(2).zero? }
      page = eligible.select { |row| (!params[:max_id] || row.id < params[:max_id]) && (!params[:since_id] || row.id > params[:since_id]) }
      expect_page(page.first(limit).map(&:account_id), params:)
    end
  end

  it 'leaves unknown parameters and malformed cursors on stock', :aggregate_failures do
    incoming(Fabricate(:account))
    [{ min_id: '1' }, { max_id: ['1'] }, { since_id: '1abc' }].each do |params|
      expect_parity(read_requests(params:), path: :fallback, reason: :unsupported_params, params:)
    end
  end

  it 'runs scope and viewer eligibility checks ahead of dispatch', :aggregate_failures do
    incoming(Fabricate(:account))
    wrong_scope = Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:follows')
    client = Fabricate(:accessible_access_token, resource_owner_id: nil, scopes: 'read:follows')
    [nil, wrong_scope, client].zip([401, 403, 422]).each do |credential, status|
      stock = read_requests(credential:)
      expect(stock.first).to eq(status)
      expect_parity(stock, path: nil, credential:)
    end

    user.update!(disabled: true)
    stock = read_requests
    expect(stock.first).to eq(403)
    expect_parity(stock, path: nil)
  end

  it 'falls back when a requester has ambiguous user rows' do
    account = Fabricate(:account)
    incoming(account)
    Fabricate(:user, account:)

    stock = read_requests
    expect(JSON.parse(stock[1]).pluck('id')).to eq([account.id.to_s])
    expect_parity(stock, path: :fallback, reason: :ambiguous_requester)
  end
end
