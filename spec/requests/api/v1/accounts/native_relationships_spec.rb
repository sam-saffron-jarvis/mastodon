# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Account relationship payloads' do
  include_context 'with API authentication', oauth_scopes: 'read:follows'

  let(:path) { '/api/v1/accounts/relationships' }
  let(:viewer) { user.account }
  let(:blocked) { Fabricate(:remote_account, domain: 'blocked.example') }
  let(:allowed) { Fabricate(:remote_account, domain: 'allowed.example') }
  let(:suspended) { Fabricate(:account, suspended: true) }
  let(:deleted) { Fabricate(:account, requested_deletion: true) }
  let(:missing_id) { 9_000_000_000_000_000_000 }

  def read_relationships(params = nil, request_headers: headers, request_path: path)
    events = capture_notifications('sql.qsql') { get request_path, params:, headers: request_headers }
    labels = events.filter_map { |event| event.payload[:label] }.grep(/\ARelationships::Reads::Queries::/)
    [response.parsed_body, labels.map { |query| query.delete_prefix('Relationships::Reads::Queries::') }]
  end

  def expect_cache_arm(params, cold_body, *queries)
    expect(read_relationships(params)).to eq([cold_body, %w(RelationshipTargets[without_suspended]) + queries])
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

    body, queries = read_relationships({ id: ids, with_suspended: 'true' })

    expect(queries).to eq(%w(RelationshipTargets BetweenAccounts BlockedDomains))
    expect(body.pluck('id')).to match_array([blocked, allowed, viewer, suspended].map { |account| account.id.to_s })
    expect(body.find { |entry| entry.fetch('id') == blocked.id.to_s }).to include(
      'following' => true, 'showing_reblogs' => true, 'notifying' => true, 'languages' => ['en'],
      'followed_by' => true, 'blocking' => true, 'blocked_by' => true, 'muting' => true,
      'muting_notifications' => false, 'muting_expires_at' => NativeMute.lookup(viewer.id, blocked.id).expires_at.iso8601,
      'requested' => true, 'requested_by' => true, 'domain_blocking' => true, 'endorsed' => true, 'note' => 'Remember 🐘'
    )
    body, queries = read_relationships({ id: ids })
    expect(queries).to eq(%w(RelationshipTargets[without_suspended] BetweenAccounts BlockedDomains))
    expect(body.pluck('id')).to_not include(suspended.id.to_s)
  end

  it 'only reads real cache misses and preserves positive and negative entries across cache arms' do
    viewer.follow!(blocked)
    AccountDomainBlock.create!(account: viewer, domain: blocked.domain)
    params = { id: [allowed.id, blocked.id, missing_id, deleted.id, suspended.id, blocked.id] }
    keys = [relationship_key(allowed.id), relationship_key(blocked.id), domain_key(allowed.domain), domain_key(blocked.domain)]
    excluded_keys = [relationship_key(missing_id), relationship_key(deleted.id), relationship_key(suspended.id)]
    Rails.cache.clear

    cold = read_relationships(params)
    expect(cold.last).to eq(%w(RelationshipTargets[without_suspended] BetweenAccounts BlockedDomains))
    cold_cache = Rails.cache.read_multi(*keys, *excluded_keys)
    expect(cold_cache).to include(domain_key(allowed.domain) => nil, domain_key(blocked.domain) => true)
    expect(cold_cache.keys).to match_array(keys)

    expect_cache_arm(params, cold.first)
    Rails.cache.delete(relationship_key(blocked.id))
    expect_cache_arm(params, cold.first, 'BetweenAccounts')
    Rails.cache.delete(domain_key(allowed.domain))
    expect_cache_arm(params, cold.first, 'BlockedDomains')
    expect(Rails.cache.read_multi(*keys)).to eq(cold_cache)

    Rails.cache.clear
    expect(read_relationships(params).first).to eq(cold.first)
    expect(Rails.cache.read_multi(*keys, *excluded_keys)).to eq(cold_cache)
  end

  it 'retains parameter coercions and stops before reading graph data on auth denial', :aggregate_failures do
    expect(read_relationships({}).first).to eq([])
    expect(read_relationships({ id: "#{blocked.id}sentinel", limit: 3 }).first.pluck('id')).to eq([blocked.id.to_s])
    expect(read_relationships({ id: [2**63] }).first).to eq([])
    expect(read_relationships({ id: [blocked.id, suspended.id], with_suspended: '0' }).first.pluck('id')).to eq([blocked.id.to_s])

    _, reads = read_relationships({ id: blocked.id }, request_headers: {})
    expect(response).to have_http_status(401)
    expect(reads).to be_empty
  end

  it 'keeps directional flags and visibility across mixed-size batches', :aggregate_failures do
    targets = Fabricate.times(12, :remote_account, domain: blocked.domain)
    AccountDomainBlock.create!(account: viewer, domain: blocked.domain)
    targets.take(8).each { |target| viewer.follow!(target, reblogs: false, notify: true) }
    targets.last(8).each { |target| target.follow!(viewer) }
    targets[2].update_columns(requested_deletion_at: Time.current)
    targets[8].update_columns(suspended_at: Time.current)

    [targets, targets.first(5), targets.last(5), [targets.last]].each do |sample|
      ids = sample.map(&:id) + [sample.last.id, missing_id]
      body, = read_relationships({ id: ids })
      expect(body.pluck('id')).to match_array((sample - [targets[2], targets[8]]).map { |target| target.id.to_s })
      body.each do |entry|
        target = targets.find { |candidate| candidate.id.to_s == entry.fetch('id') }
        expect(entry).to include('following' => targets.take(8).include?(target), 'followed_by' => targets.last(8).include?(target), 'domain_blocking' => true)
      end
    end
  end

  describe 'browser batches' do
    let(:ids) { [allowed.id, suspended.id, missing_id, deleted.id, viewer.id, blocked.id, allowed.id] }
    let(:query) { browser_query(ids) }

    def browser_query(target_ids, key: 'id[]', flag_last: false)
      id_params = target_ids.map { |id| "#{key}=#{id}" }.join('&')
      flag_last ? "#{id_params}&with_suspended=true" : "with_suspended=true&#{id_params}"
    end

    def read_browser_batch(request_query = query, **)
      read_relationships(request_path: "#{path}?#{request_query}", **)
    end

    def revoke_in_per_token_throttle
      bucket = "throttle_per_token_api:#{token.id}"
      allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
        count.call(key, period).tap do
          token.update_column(:revoked_at, Time.current) if key == bucket && token.revoked_at.nil?
        end
      end
    end

    before do
      user.update!(current_sign_in_at: Time.current)
      token.update!(last_used_at: Time.current)
    end

    it 'reads relationships written in the current transaction' do
      viewer.follow!(blocked)

      body, = read_browser_batch
      expect(body).to include(a_hash_including('id' => blocked.id.to_s, 'following' => true))
    end

    context 'with committed accounts', :clean_committed_records, use_transactional_tests: false do
      it 'preserves cache payloads across reads then refreshes the invalidated edge', :aggregate_failures do
        viewer.follow!(blocked, reblogs: false, notify: true, languages: %w(en fr))
        AccountDomainBlock.create!(account: viewer, domain: blocked.domain)
        query
        Rails.cache.clear
        body, cold = read_browser_batch
        expect(cold).to eq(%w(RelationshipTargets BetweenAccounts BlockedDomains))
        expect(body).to include(a_hash_including('id' => blocked.id.to_s, 'following' => true, 'domain_blocking' => true))
        expect(read_browser_batch).to eq([body, ['RelationshipTargets']])

        viewer.unfollow!(blocked)
        refreshed, queries = read_browser_batch
        expect(refreshed).to include(a_hash_including('id' => blocked.id.to_s, 'following' => false, 'domain_blocking' => true))
        expect(queries).to eq(%w(RelationshipTargets BetweenAccounts))
      end

      it 'supports a 39-ID encoded batch, alternate request shapes, cookies and prevented writes', :aggregate_failures do
        baseline, = read_browser_batch
        expect(baseline.pluck('id')).to match_array([allowed, suspended, viewer, blocked].map { |account| account.id.to_s })
        encoded_query = browser_query(ids + [2**63 - 1] * 32, key: 'id%5b%5d', flag_last: true)
        expect(read_browser_batch(encoded_query).first).to eq(baseline)
        expect(read_browser_batch("#{query}&format=json", request_headers: headers.merge('Cookie' => 'relationship=present')).first).to eq(baseline)
        ActiveRecord::Base.connected_to(role: :writing, prevent_writes: true) do
          expect(read_browser_batch.first).to eq(baseline)
        end
        ClimateControl.modify REPLICA_DB_NAME: 'relationship-test-replica' do
          expect(read_browser_batch.first).to eq(baseline)
        end
      end

      it 'rejects a bearer revoked after the throttle classifies it', :aggregate_failures do
        query
        revoke_in_per_token_throttle

        _, labels = read_browser_batch
        expect(response).to have_http_status(401)
        expect(labels).to be_empty
        expect(token.reload.revoked_at).to be_present
      end

      it 'rejects a valid ownerless bearer without reading relationship data', :aggregate_failures do
        token.update!(resource_owner_id: nil)
        encoded_query = browser_query(1901..1907, key: 'id%5B%5D', flag_last: true)

        _, labels = read_browser_batch(encoded_query)
        expect(response).to have_http_status(422)
        expect(labels).to be_empty
        revoke_in_per_token_throttle
        _, labels = read_browser_batch(encoded_query)
        expect(response).to have_http_status(401)
        expect(labels).to be_empty
      end
    end
  end
end
