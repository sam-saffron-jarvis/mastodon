# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native familiar followers API' do
  include_context 'with API authentication', oauth_scopes: 'read:follows'

  let(:path) { '/api/v1/accounts/familiar_followers' }
  let(:target) { Fabricate(:account, id: 117_733_890_259_194_309) }

  def read_followers(params, native:, request_headers: headers)
    events = []
    queries = []
    observer = ->(*args) { events << args.last.slice(:endpoint, :path, :reason) }
    sql = ->(*args) { queries << args.last[:label] }
    ActiveSupport::Notifications.subscribed(observer, 'native.web_client_read') do
      ActiveSupport::Notifications.subscribed(sql, 'sql.qsql') do
        get path, params:, headers: native ? request_headers.merge('X-Qsql-Native' => '1') : request_headers
      end
    end
    [[response.status, response.body, response.headers.values_at('Link', 'ETag', 'Cache-Control', 'Vary')], events, queries]
  end

  def expect_parity(params, route: :native, reason: :supported, status: 200, request_headers: headers)
    candidate, events, queries = read_followers(params, native: true, request_headers:)
    stock, stock_events = read_followers(params, native: false, request_headers:)

    expect(candidate.first).to eq(status)
    expect(candidate).to eq(stock)
    expect(stock_events).to be_empty
    expect(events).to eq(route ? [{ endpoint: :familiar_followers, path: route, reason: }] : [])
    [JSON.parse(candidate[1]), queries.grep(/NativeFamiliarFollowerQueries/)]
  end

  it 'ports the exact demo scalar URL and loads overlapping profiles with the stock serializer' do
    local = Fabricate(:account, locked: true, note: 'Hello <world>')
    remote = Fabricate(:remote_account)
    outsider = Fabricate(:account)
    [local, remote].each { |follower| user.account.follow!(follower) }
    [remote, outsider, local].each { |follower| follower.follow!(target) }
    NativeMute.create!(account: user.account, target_account: local)
    Block.create!(account: remote, target_account: user.account)

    body, queries = expect_parity({ id: target.id })

    expect(body.sole.fetch('id')).to eq(target.id.to_s)
    expect(body.sole.fetch('accounts').pluck('id')).to contain_exactly(local.id.to_s, remote.id.to_s)
    expect(queries.size).to eq(3)
  end

  it 'keeps duplicate, missing, hidden, suspended and deleted targets and followers distinct' do
    hidden = Fabricate(:account, hide_collections: true)
    suspended = Fabricate(:account)
    deleted = Fabricate(:account)
    hidden_follower = Fabricate(:account, hide_collections: true)
    suspended_follower = Fabricate(:account)
    deleted_follower = Fabricate(:account)
    followers = [hidden_follower, suspended_follower, deleted_follower]
    followers.each { |follower| user.account.follow!(follower) }
    [target, hidden, suspended, deleted].each do |account|
      followers.each { |follower| follower.follow!(account) }
    end
    suspended.update_columns(suspended_at: Time.current)
    deleted.update_columns(requested_deletion_at: Time.current)
    suspended_follower.update_columns(suspended_at: Time.current, hide_collections: nil)
    deleted_follower.update_columns(requested_deletion_at: Time.current)

    body, = expect_parity({ id: [deleted.id, suspended.id, target.id, 9_000_000_000_000_000_000, hidden.id, target.id] })
    results = body.index_by { |entry| entry.fetch('id') }

    expect(results.keys).to contain_exactly(target.id.to_s, hidden.id.to_s)
    expect(results.fetch(hidden.id.to_s).fetch('accounts')).to be_empty
    expect(results.fetch(target.id.to_s).fetch('accounts')).to contain_exactly(
      include('id' => suspended_follower.id.to_s, 'suspended' => true),
      include('id' => deleted_follower.id.to_s, 'suspended' => true)
    )
  end

  it 'returns native empty results and preserves unsupported parameter and auth handling' do
    expect(expect_parity({ id: target.id }).first).to eq([{ 'id' => target.id.to_s, 'accounts' => [] }])
    expect(expect_parity({}).first).to eq([])
    expect_parity({ id: "#{target.id}noncanonical" }, route: :fallback, reason: :unsupported_account_id)
    expect_parity({ id: [2**63] }, route: :fallback, reason: :unsupported_account_id)
    expect_parity({ id: target.id, limit: 2 }, route: :fallback, reason: :unsupported_params)
    expect_parity({ id: target.id }, route: nil, status: 401, request_headers: {})
  end

  it 'preserves the complete response, including row order, over seeded graph and request shapes' do
    random = Random.new(813_540)
    targets = Array.new(12) { Fabricate(:remote_account, hide_collections: [false, nil, true].sample(random:)) }.shuffle(random:)
    friends = Array.new(12) { Fabricate(:remote_account, hide_collections: [false, nil, true].sample(random:)) }.shuffle(random:)
    friends.each do |friend|
      user.account.follow!(friend) if random.rand(5).positive?
      targets.shuffle(random:).each { |account| friend.follow!(account) if random.rand(3).zero? }
      NativeMute.create!(account: user.account, target_account: friend) if random.rand(4).zero?
      Block.create!(account: friend, target_account: user.account) if random.rand(4).zero?
    end
    targets.first(2).each { |account| account.update_columns(suspended_at: Time.current) }
    targets.last(2).each { |account| account.update_columns(requested_deletion_at: Time.current) }
    ids = targets.map(&:id) + [9_000_000_000_000_000_000]

    30.times do
      sample = ids.sample(random.rand(1..ids.size), random:)
      sample += sample.sample(2, random:) if random.rand(2).zero?
      expect_parity({ id: sample.one? && random.rand(2).zero? ? sample.first : sample })
    end
  end
end
