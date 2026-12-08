# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native account relationships API' do
  include_context 'with API authentication', oauth_scopes: 'read:follows'

  let(:path) { '/api/v1/accounts/relationships' }
  let(:viewer) { user.account }
  let(:blocked) { Fabricate(:remote_account, domain: 'blocked.example') }
  let(:allowed) { Fabricate(:remote_account, domain: 'allowed.example') }
  let(:suspended) { Fabricate(:account, suspended: true) }
  let(:deleted) { Fabricate(:account, requested_deletion: true) }
  let(:missing_id) { 9_000_000_000_000_000_000 }

  def read_relationships(params, native:, request_headers: headers)
    events = []
    queries = []
    observer = ->(*args) { events << args.last.slice(:endpoint, :path, :reason) }
    sql = ->(*args) { queries << args.last[:label] }
    ActiveSupport::Notifications.subscribed(observer, 'native.polled_read') do
      ActiveSupport::Notifications.subscribed(sql, 'sql.qsql') do
        get path, params:, headers: native ? request_headers.merge('X-Qsql-Native' => '1') : request_headers
      end
    end
    [[response.status, response.body, response.headers.values_at('Link', 'ETag', 'Cache-Control', 'Vary')],
     events, queries.grep(/\ANativePolledReadQueries::/).map { |query| query.delete_prefix('NativePolledReadQueries::') }]
  end

  def expect_candidate(result, route: :native, reason: :supported, status: 200)
    expect(result.first.first).to eq(status)
    expect(result[1]).to eq(route ? [{ endpoint: :relationships, path: route, reason: }] : [])
    JSON.parse(result.first[1])
  end

  def expect_parity(params, **)
    Rails.cache.clear
    candidate = read_relationships(params, native: true)
    body = expect_candidate(candidate, **)
    Rails.cache.clear
    stock, events, queries = read_relationships(params, native: false)
    expect(candidate.first).to eq(stock)
    expect(events).to be_empty
    expect(queries).to be_empty
    [body, candidate.last]
  end

  def expect_cache_arm(params, cold_response, *queries)
    result = read_relationships(params, native: true)
    expect([result.first, result.last]).to eq([cold_response, %w(RelationshipTargets[without_suspended]) + queries])
  end

  def relationship_key(id)
    ['relationships', viewer.id, id]
  end

  def domain_key(domain)
    ['exclude_domains', viewer.id, domain]
  end

  it 'retains every stock relationship field and the unsorted target order, including with_suspended' do
    viewer.follow!(blocked, reblogs: false, notify: false, languages: ['en'])
    blocked.follow!(viewer)
    FollowRequests.create!(account: viewer, target_account: blocked, show_reblogs: true, notify: true, languages: ['fr'])
    FollowRequests.create!(account: blocked, target_account: viewer)
    Block.create!(account: viewer, target_account: blocked)
    Block.create!(account: blocked, target_account: viewer)
    NativeMute.create!(account: viewer, target_account: blocked, hide_notifications: false, expires_at: 3.days.from_now)
    AccountPin.create!(account: viewer, target_account: blocked)
    AccountNote.create!(account: viewer, target_account: blocked, comment: 'Remember 🐘')
    AccountDomainBlock.create!(account: viewer, domain: blocked.domain)
    ids = [allowed.id, suspended.id, missing_id, deleted.id, viewer.id, blocked.id, allowed.id, blocked.id]

    body, queries = expect_parity({ id: ids, with_suspended: 'true' })

    expect(queries).to eq(%w(RelationshipTargets Relationships DomainBlocks))
    expect(body.pluck('id')).to match_array([blocked, allowed, viewer, suspended].map { |account| account.id.to_s })
    expect(body.find { |entry| entry.fetch('id') == blocked.id.to_s }).to include(
      'following' => true, 'showing_reblogs' => true, 'notifying' => true, 'languages' => ['en'],
      'followed_by' => true, 'blocking' => true, 'blocked_by' => true, 'muting' => true,
      'muting_notifications' => false, 'muting_expires_at' => NativeMute.lookup(viewer.id, blocked.id).expires_at.iso8601,
      'requested' => true, 'requested_by' => true, 'domain_blocking' => true, 'endorsed' => true, 'note' => 'Remember 🐘'
    )
    body, queries = expect_parity({ id: ids })
    expect(queries).to eq(%w(RelationshipTargets[without_suspended] Relationships DomainBlocks))
    expect(body.pluck('id')).to_not include(suspended.id.to_s)
  end

  it 'only reads real cache misses and preserves positive and negative entries across cache arms' do
    viewer.follow!(blocked)
    AccountDomainBlock.create!(account: viewer, domain: blocked.domain)
    params = { id: [allowed.id, blocked.id, missing_id, deleted.id, suspended.id, blocked.id] }
    keys = [relationship_key(allowed.id), relationship_key(blocked.id), domain_key(allowed.domain), domain_key(blocked.domain)]
    excluded_keys = [relationship_key(missing_id), relationship_key(deleted.id), relationship_key(suspended.id)]
    Rails.cache.clear

    cold = read_relationships(params, native: true)
    expect(cold.last).to eq(%w(RelationshipTargets[without_suspended] Relationships DomainBlocks))
    cold_cache = Rails.cache.read_multi(*keys, *excluded_keys)
    expect(cold_cache).to include(domain_key(allowed.domain) => nil, domain_key(blocked.domain) => true)
    expect(cold_cache.keys).to match_array(keys)

    expect_cache_arm(params, cold.first)
    Rails.cache.delete(relationship_key(blocked.id))
    expect_cache_arm(params, cold.first, 'Relationships')
    Rails.cache.delete(domain_key(allowed.domain))
    expect_cache_arm(params, cold.first, 'DomainBlocks')
    expect(Rails.cache.read_multi(*keys)).to eq(cold_cache)

    Rails.cache.clear
    expect(read_relationships(params, native: false).first).to eq(cold.first)
    expect(Rails.cache.read_multi(*keys, *excluded_keys)).to eq(cold_cache)
  end

  it 'keeps stock parameter coercions on unsupported requests and stops before dispatch on failed auth' do
    expect(expect_parity({}).first).to eq([])
    expect_parity({ id: blocked.id, with_suspended: '0' })
    expect_parity({ id: blocked.id, limit: 3 }, route: :fallback, reason: :unsupported_params)
    expect_parity({ id: "#{blocked.id}sentinel" }, route: :fallback, reason: :unsupported_account_id)
    expect_parity({ id: [2**63] }, route: :fallback, reason: :unsupported_account_id)
    expect_parity({ id: [blocked.id, suspended.id], with_suspended: ['true'] }, route: :fallback, reason: :unsupported_with_suspended)
    unauthenticated = read_relationships({ id: blocked.id }, native: true, request_headers: {})
    expect_candidate(unauthenticated, route: nil, status: 401)
    expect(unauthenticated.last).to be_empty
  end

  it 'matches complete responses for seeded requests over a mixed-size cacheable relationship graph' do
    random = Random.new(378_010)
    targets = Array.new(40) { Fabricate(:remote_account, domain: %w(one.example two.example three.example).sample(random:)) }.shuffle(random:)
    AccountDomainBlock.create!(account: viewer, domain: 'one.example')
    targets.each do |target|
      viewer.follow!(target, reblogs: random.rand(2).zero?, notify: random.rand(2).zero?) if random.rand(3).zero?
      target.follow!(viewer) if random.rand(3).zero?
      NativeMute.create!(account: viewer, target_account: target, hide_notifications: random.rand(2).zero?) if random.rand(5).zero?
      Block.create!(account: target, target_account: viewer) if random.rand(5).zero?
    end
    targets.first(4).each { |target| target.update_columns(suspended_at: Time.current) }
    targets.last(4).each { |target| target.update_columns(requested_deletion_at: Time.current) }
    ids = targets.map(&:id) + [missing_id, viewer.id]

    30.times do
      sample = ids.sample(random.rand(1..ids.size), random:)
      sample += sample.sample(2, random:) if random.rand(2).zero?
      expect_parity({ id: sample.one? && random.rand(2).zero? ? sample.first : sample, with_suspended: %w(true false 0).sample(random:) })
    end
  end
end
