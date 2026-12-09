# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Follow requests index pagination' do
  let(:user) { Fabricate(:user, account_attributes: { locked: true }) }
  let(:viewer) { user.account }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:follows') }

  def read_requests(params: {}, credential: token)
    headers = {}
    headers['Authorization'] = "Bearer #{credential.token}" if credential
    get '/api/v1/follow_requests', headers:, params: params
    response
  end

  def expect_page(ids, params: {})
    read_requests(params:)
    expect(response).to have_http_status(200)
    expect(response.parsed_body.pluck(:id)).to eq(ids.map(&:to_s))
  end

  def incoming(account)
    fabricate_follow_request(account:, target_account: viewer)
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
    fabricate_follow_request(account: requester.account)
    fabricate_follow_request(account: remote)

    read_requests
    local_json, remote_json = response.parsed_body
    expect(response).to have_http_status(200)
    expect(local_json).to include(id: requester.account_id.to_s, noindex: true, statuses_count: 9, roles: [{ id: role.id.to_s, name: role.name, color: role.color }])
    expect(remote_json).to include(id: remote.id.to_s, limited: true, moved: a_hash_including(id: moved.id.to_s))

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

  it 'ignores unsupported params and bounds pagination using the provided cursor' do
    account = Fabricate(:account)
    request = incoming(account)
    expect_page([account.id], params: { min_id: request.id.to_s })
    expect_page([], params: { max_id: request.id.to_s })
  end

  it 'raises the stock pagination error for a zero limit with matching accounts', :aggregate_failures do
    incoming(Fabricate(:account))

    expect { read_requests(params: { limit: 0 }) }.to raise_error(NoMethodError) do |error|
      expect(error.name).to eq(:follow_requests)
      expect(error.receiver).to be_nil
    end
  end

  it 'raises the same pagination error on an empty inbox when a nonnumeric limit coerces to zero' do
    expect { read_requests(params: { limit: 'abc' }) }.to raise_error(NoMethodError, "undefined method 'follow_requests' for nil")
  end

  it 'returns an empty page without a Link when a positive limit has no matches', :aggregate_failures do
    request = incoming(Fabricate(:account))

    expect_page([], params: { limit: 1, max_id: request.id })
    expect(response.headers['Link']).to be_nil
  end

  it 'retains scope and viewer eligibility requirements', :aggregate_failures do
    incoming(Fabricate(:account))
    wrong_scope = Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:follows')
    client = Fabricate(:accessible_access_token, resource_owner_id: nil, scopes: 'read:follows')
    [nil, wrong_scope, client].zip([401, 403, 422]).each do |credential, status|
      expect(read_requests(credential:)).to have_http_status(status)
    end

    user.update!(disabled: true)
    expect(read_requests).to have_http_status(403)
  end

  it 'lists an account only once when it has multiple user rows' do
    account = Fabricate(:account)
    incoming(account)
    Fabricate(:user, account:)

    expect_page([account.id])
  end
end
