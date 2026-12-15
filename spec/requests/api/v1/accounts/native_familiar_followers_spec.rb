# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Familiar follower graph' do
  include_context 'with API authentication', oauth_scopes: 'read:follows'

  let(:path) { '/api/v1/accounts/familiar_followers' }
  let(:target) { Fabricate(:account, id: 117_733_890_259_194_309) }

  def read_followers(params, request_headers: headers)
    events = capture_notifications('sql.qsql') { get path, params:, headers: request_headers }
    [response.parsed_body, events.filter_map { |event| event.payload[:label] }.grep(/FamiliarFollower/)]
  end

  it 'ports the exact demo scalar URL and loads overlapping profiles with the stock serializer' do
    local = Fabricate(:account, locked: true, note: 'Hello <world>')
    remote = Fabricate(:remote_account)
    outsider = Fabricate(:account)
    [local, remote].each { |follower| user.account.follow!(follower) }
    [remote, outsider, local].each { |follower| follower.follow!(target) }
    NativeMute.create!(account: user.account, target_account: local)
    Block.create!(account: remote, target_account: user.account)

    body, queries = read_followers({ id: target.id })

    expect(body.sole.fetch('id')).to eq(target.id.to_s)
    expect(body.sole.fetch('accounts').pluck('id')).to eq([remote.id.to_s, local.id.to_s])
    expect(queries.size).to eq(2)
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

    body, = read_followers({ id: [deleted.id, suspended.id, target.id, 9_000_000_000_000_000_000, hidden.id, target.id] })
    results = body.index_by { |entry| entry.fetch('id') }

    expect(results.keys).to contain_exactly(target.id.to_s, hidden.id.to_s)
    expect(results.fetch(hidden.id.to_s).fetch('accounts')).to be_empty
    expect(results.fetch(target.id.to_s).fetch('accounts')).to contain_exactly(
      include('id' => suspended_follower.id.to_s, 'suspended' => true),
      include('id' => deleted_follower.id.to_s, 'suspended' => true)
    )
  end

  it 'returns empty results and preserves ID coercion without bypassing authorization', :aggregate_failures do
    empty_target = [{ 'id' => target.id.to_s, 'accounts' => [] }]
    expect(read_followers({ id: target.id }).first).to eq(empty_target)
    expect(read_followers({}).first).to eq([])
    expect(read_followers({ id: "#{target.id}suffix", limit: 2 }).first).to eq(empty_target)
    expect(read_followers({ id: [2**63] }).first).to eq([])
    _, labels = read_followers({ id: target.id }, request_headers: {})
    expect(response).to have_http_status(401)
    expect(labels).to be_empty
  end

  it 'preserves the complete response, including row order, over seeded graph and request shapes' do
    random = Random.new(813_540)
    targets = Array.new(12) { Fabricate(:remote_account, hide_collections: [false, nil, true].sample(random:)) }.shuffle(random:)
    friends = Array.new(12) { Fabricate(:remote_account, hide_collections: [false, nil, true].sample(random:)) }.shuffle(random:)
    overlaps = Hash.new { |groups, id| groups[id] = [] }
    friends.each do |friend|
      viewer_follows = random.rand(5).positive?
      user.account.follow!(friend) if viewer_follows
      targets.shuffle(random:).each do |account|
        next unless random.rand(3).zero?

        friend.follow!(account)
        overlaps[account.id] << friend.id.to_s if viewer_follows && !friend.hide_collections?
      end
      NativeMute.create!(account: user.account, target_account: friend) if random.rand(4).zero?
      Block.create!(account: friend, target_account: user.account) if random.rand(4).zero?
    end
    targets.first(2).each { |account| account.update_columns(suspended_at: Time.current) }
    targets.last(2).each { |account| account.update_columns(requested_deletion_at: Time.current) }
    ids = targets.map(&:id) + [9_000_000_000_000_000_000]

    30.times do
      sample = ids.sample(random.rand(1..ids.size), random:)
      sample += sample.sample(2, random:) if random.rand(2).zero?
      body, = read_followers({ id: sample.one? && random.rand(2).zero? ? sample.first : sample })
      expected = (targets[2...-2].select { |account| sample.include?(account.id) }).to_h do |account|
        [account.id.to_s, account.hide_collections? ? [] : overlaps.fetch(account.id, [])]
      end
      expect(body.to_h { |group| [group.fetch('id'), group.fetch('accounts').pluck('id')] }).to eq(expected)
    end
  end
end
