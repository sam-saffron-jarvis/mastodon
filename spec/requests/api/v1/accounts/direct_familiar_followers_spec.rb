# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Familiar follower profile responses' do
  include_context 'with API authentication', oauth_scopes: 'read:follows'

  let(:path) { '/api/v1/accounts/familiar_followers' }
  let(:target) { Fabricate(:account, id: 117_733_890_259_194_309) }
  let(:query) { "id=#{target.id}" }

  def read_followers(request_query = query, request_headers: headers)
    events = capture_notifications('sql.qsql') { get "#{path}?#{request_query}", headers: request_headers }
    [response.parsed_body, events.filter_map { |event| event.payload[:label] }.grep(/FamiliarFollower/)]
  end

  def overlap(follower, account = target)
    user.account.follow!(follower)
    follower.follow!(account)
  end

  it 'sees uncommitted intersections in the owner transaction' do
    follower = Fabricate(:account)
    overlap(follower)

    body, = read_followers
    expect(body.sole.fetch('accounts').pluck('id')).to eq([follower.id.to_s])
  end

  it 'serializes role, feature policy, noindex and emoji using the account serializer', :aggregate_failures do
    role = Fabricate(:user_role, highlighted: true)
    local_user = Fabricate(:user, role:, settings_attributes: { 'noindex' => true })
    emoji = Fabricate(:custom_emoji)
    local_user.account.update!(locked: true, discoverable: true, note: "Hello :#{emoji.shortcode}:")
    overlap(local_user.account)

    body, = read_followers
    profile = body.sole.fetch('accounts').sole
    expect(profile).to include('noindex' => true, 'roles' => [include('id' => role.id.to_s)], 'emojis' => [include('shortcode' => emoji.shortcode)])
    expect(profile.fetch('feature_approval')).to include('current_user' => 'automatic')
  end

  it 'omits unavailable targets and keeps hidden targets and unavailable follower shells separate', :aggregate_failures do
    hidden = Fabricate(:account, hide_collections: true)
    suspended = Fabricate(:account, suspended: true)
    deleted = Fabricate(:account, requested_deletion: true)
    unavailable = Fabricate(:remote_account, note: 'not visible')
    overlap(unavailable)
    overlap(Fabricate(:account), hidden)
    unavailable.update_columns(suspended_at: Time.current)

    body, = read_followers
    expect(body.sole.fetch('accounts')).to contain_exactly(include('id' => unavailable.id.to_s, 'suspended' => true, 'note' => ''))
    hidden_body, labels = read_followers("id=#{hidden.id}")
    expect(hidden_body).to eq([{ 'id' => hidden.id.to_s, 'accounts' => [] }])
    expect(labels).to contain_exactly(a_string_ending_with('::FamiliarFollowerTargets'))
    [suspended.id, deleted.id, (2**63) - 1].each { |id| expect(read_followers("id=#{id}").first).to eq([]) }
  end

  it 'handles scalar and array encodings, extra parameters and unrelated cookies', :aggregate_failures do
    overlap(Fabricate(:account))
    body, = read_followers
    ["id%5B%5D=#{target.id}", "#{query}&#{query}", "id=0#{target.id}", "#{query}&limit=2", "#{query}&format=json"].each do |alternative|
      expect(read_followers(alternative).first).to eq(body)
    end
    expect(read_followers(request_headers: headers.merge('Cookie' => 'probe=present')).first).to eq(body)
    expect(read_followers("id=#{2**63}").first).to eq([])
  end

  it 'serializes nested moves and local profile mentions', :aggregate_failures do
    follower = Fabricate(:account, moved_to_account: Fabricate(:account))
    overlap(follower)
    body, = read_followers
    expect(body.sole.fetch('accounts').sole.fetch('moved')).not_to be_nil

    follower.update_columns(moved_to_account_id: nil, note: "Hello @#{user.account.username}")
    body, = read_followers
    expect(body.sole.fetch('accounts').sole.fetch('note')).to include('class="u-url mention"')
  end

  it 'keeps missing, invalid, expired, ownerless, and wrong-scope credentials outside graph loading', :aggregate_failures do
    expect_denied(401, request_headers: {})
    expect_denied(401, request_headers: { 'Authorization' => 'Bearer no-such-token' })
    token.update!(scopes: 'read:accounts')
    expect_denied(403)
    token.update!(scopes: 'read:follows', created_at: 1.hour.ago, expires_in: 60)
    expect_denied(401)
    token.update!(expires_in: nil, resource_owner_id: nil)
    expect_denied(422)
  end

  it 'rejects revocation after Rack classifies the bearer', :clean_committed_records, use_transactional_tests: false do
    user.update!(current_sign_in_at: Time.current)
    token.update!(last_used_at: Time.current)
    query
    bucket = "throttle_per_token_api:#{token.id}"
    allow(MastodonRequestThrottle.cache).to receive(:count).and_wrap_original do |count, key, period|
      count.call(key, period).tap do
        token.update_column(:revoked_at, Time.current) if key == bucket && token.revoked_at.nil?
      end
    end

    expect_denied(401)
    expect(token.reload.revoked_at).to be_present
  end

  def expect_denied(status, **)
    _, labels = read_followers(**)
    expect(response).to have_http_status(status)
    expect(labels).to be_empty
  end
end
