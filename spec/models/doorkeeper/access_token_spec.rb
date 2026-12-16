# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Doorkeeper::AccessToken do
  it 'refreshes a locked token in one query while keeping its public IP and scope attributes', :aggregate_failures do
    token = Fabricate(:access_token, scopes: 'read', last_used_ip: '192.0.2.1')
    stale = described_class.find(token.id)
    token.update_column(:last_used_ip, '192.0.2.2')
    stale.scopes = 'write'

    events = capture_notifications('sql.qsql') { stale.with_lock { expect(stale).not_to have_changes_to_save } }

    expect(events.map { |event| event.payload[:label] }).to eq(['DoorkeeperQueries::AccessTokenQueries::FindForUpdate'])
    expect(stale.last_used_ip).to eq(IPAddr.new('192.0.2.2'))
    expect(stale.attributes).to include('last_used_ip' => '192.0.2.2', 'scopes' => 'read')
  end

  it 'does not write stale credential binds when touching an unrelated column', :aggregate_failures do
    token = Fabricate(:access_token, scopes: 'read', use_refresh_token: true)
    stale = described_class.find(token.id)
    token.update_columns(scopes: 'write', revoked_at: 1.minute.ago)
    stale.last_used_ip = '192.0.2.42'
    query = DoorkeeperQueries::AccessTokenQueries::UpdateAll
    allow(query).to receive(:call).and_call_original

    expect(stale.update_column(:last_used_at, Time.current)).to be true

    expect(query).to have_received(:call).with(anything, hash_including(changed: ['last_used_at'], token: nil, refresh_token: nil, scopes: nil, revoked_at: nil, last_used_ip: nil))
    expect(stale.will_save_change_to_last_used_ip?).to be true
    expect(token.reload).to be_revoked
    expect(token.scopes_string).to eq('write')
    expect(token.last_used_ip).to be_nil
  end

  describe '#web_push_subscriptions' do
    it 'reads and removes only the subscriptions for this token', :aggregate_failures do
      user = Fabricate(:user)
      token = Fabricate(:access_token, resource_owner_id: user.id)
      own = Fabricate(:web_push_subscription, user:, access_token: token)
      other = Fabricate(:web_push_subscription, user:)

      loaded = token.web_push_subscriptions.sole
      expect(loaded.id).to eq(own.id)
      expect(loaded.access_token).to eq(token)
      Web::PushSubscription.delete_for_tokens([token.id])
      expect(token.web_push_subscriptions).to be_empty
      expect(other.reload.user_id).to eq(user.id)
    end
  end

  describe 'Validations' do
    subject { Fabricate :access_token }

    it { is_expected.to validate_presence_of(:token) }
  end

  describe 'credential generation' do
    it 'passes typed generator inputs and stores only transformed credentials', :aggregate_failures do
      owner = Fabricate(:user)
      application = Fabricate(:application, scopes: 'read write')
      timestamp = 1.minute.ago.floor(6)
      generator = Class.new { def self.generate(_attributes); end }
      stub_const('TestOAuthTokenGenerator', generator)
      strategy = Doorkeeper::SecretStoring::Sha256Hash
      allow(Doorkeeper.config).to receive_messages(access_token_generator: 'TestOAuthTokenGenerator', token_secret_strategy: strategy, custom_access_token_attributes: ['last_used_at'])
      allow(generator).to receive(:generate).and_return('generated-access-secret')

      token = described_class.create!(application:, resource_owner_id: owner.id, scopes: 'read write', created_at: timestamp, expires_in: 60, last_used_at: timestamp, use_refresh_token: true)

      expect(generator).to have_received(:generate).with(application:, resource_owner_id: owner.id, scopes: Doorkeeper::OAuth::Scopes.from_string('read write'), created_at: timestamp, expires_in: 60, 'last_used_at' => timestamp)
      expect(token.plaintext_token).to eq('generated-access-secret')
      expect(token.token).to eq(strategy.transform_secret(token.plaintext_token))
      expect(token.plaintext_refresh_token).to be_present
      expect(token.refresh_token).to eq(strategy.transform_secret(token.plaintext_refresh_token))
      expect(described_class.by_token(token.plaintext_token).plaintext_token).to be_nil
      expect(described_class.by_refresh_token(token.plaintext_refresh_token).plaintext_refresh_token).to be_nil
    end

    it 'uses the built-in credential generator when saving without validation' do
      allow(Doorkeeper.config).to receive(:access_token_generator).and_return('MissingOAuthTokenGenerator')
      token = described_class.new(use_refresh_token: true)

      token.save!(validate: false)

      expect(token.reload).to have_attributes(token: be_present, refresh_token: be_present)
    end
  end

  describe 'access token retention' do
    it 'deletes expired tokens in batches without expiring the boundary itself', :aggregate_failures do
      freeze_time do
        stub_const('OAuthTokens::Retention::BATCH_SIZE', 1)
        current = Fabricate(:access_token, expires_in: 10.hours)
        boundary = Fabricate(:access_token, created_at: 5.minutes.ago, expires_in: 5.minutes)
        expired = Array.new(2) { Fabricate(:access_token, created_at: 10.minutes.ago, expires_in: 5.minutes) }

        OAuthTokens::Retention.purge
        expired.each { |token| expect { token.reload }.to raise_error(Mastodon::Persistence::RecordNotFound) }
        expect(current.reload).to be_persisted
        expect(boundary.reload).to be_persisted
      end
    end

    it 'purges by ID without instantiating token records or sending stream events', :aggregate_failures do
      Fabricate(:access_token, revoked_at: 1.minute.ago)
      expect(described_class).not_to receive(:instantiate)
      allow(redis).to receive(:publish)

      events = capture_notifications('sql.qsql') { OAuthTokens::Retention.purge }

      expect(events.map { |event| event.payload[:label] }).to eq(%w(OAuthTokens::Retention::Queries::DeleteExpired OAuthTokens::Retention::Queries::DeleteRevoked))
      expect(redis).not_to have_received(:publish)
    end

    it 'removes a revocation only after its time', :aggregate_failures do
      freeze_time do
        revoked = Fabricate(:access_token, revoked_at: 10.minutes.ago)
        future = Fabricate(:access_token, revoked_at: 10.minutes.from_now)
        boundary = Fabricate(:access_token, revoked_at: Time.current)
        OAuthTokens::Retention.purge
        expect { revoked.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
        expect(future.reload).to be_persisted
        expect(boundary.reload).to be_persisted
      end
    end
  end

  it 'revokes the owner’s tokens newest first without including tokens issued after the first batch', :aggregate_failures do
    stub_const('OAuthTokens::Revocation::BATCH_SIZE', 1)
    user = Fabricate(:user)
    app = Fabricate(:application)
    owned = Fabricate(:access_token, resource_owner_id: user.id, application: app)
    future = Fabricate(:access_token, resource_owner_id: user.id, application: app, revoked_at: 1.day.from_now)
    other = Fabricate(:access_token, resource_owner_id: Fabricate(:user).id, application: app)
    ownerless = Fabricate(:access_token, application: app)
    later = nil
    batches = []
    allow(Web::PushSubscription).to receive(:delete_for_tokens).and_wrap_original do |delete, ids|
      batches << ids
      later ||= Fabricate(:access_token, resource_owner_id: user.id)
      delete.call(ids)
    end

    OAuthTokens::Revocation.for_owner!(user.id)

    expect(batches).to eq([[future.id], [owned.id]])
    expect(owned.reload).to be_revoked
    expect(future.reload.revoked_at).to be <= Time.current
    [other, ownerless, later].each { |record| expect(record.reload.revoked_at).to be_nil }
  end

  it 'erases IPs in bounded batches only for tokens strictly older than the cutoff', :aggregate_failures do
    stub_const('OAuthTokens::Retention::BATCH_SIZE', 1)
    before = 1.year.ago.floor(6)
    old = Array.new(2) { Fabricate(:access_token, last_used_at: before - 1.second, last_used_ip: '192.0.2.2') }
    boundary = Fabricate(:access_token, last_used_at: before, last_used_ip: '192.0.2.3')
    unused = Fabricate(:access_token, last_used_at: nil, last_used_ip: '192.0.2.4')
    OAuthTokens::Retention.erase_old_ips(before:)
    old.each { |token| expect(token.reload.last_used_ip).to be_nil }
    expect(boundary.reload.last_used_ip).to be_present
    expect(unused.reload.last_used_ip).to be_present
  end

  it 'matches the newest authorized token across pages without crossing client and owner boundaries', :aggregate_failures do
    allow(Doorkeeper.configuration).to receive(:token_lookup_batch_size).and_return(1)
    app = Fabricate(:application, scopes: 'read write')
    owner = Fabricate(:user)
    scopes = Doorkeeper::OAuth::Scopes.from_string('read')
    args = { application: app, resource_owner_id: owner.id, scopes: 'read' }
    recent = Fabricate(:access_token, **args, created_at: 1.hour.ago)
    Fabricate(:access_token, **args, created_at: 2.hours.ago)
    expired = Fabricate(:access_token, **args, created_at: 10.minutes.ago, expires_in: 5.minutes)
    Fabricate(:access_token, **args, revoked_at: Time.current)
    Fabricate(:access_token, **args.merge(scopes: 'write'))
    Fabricate(:access_token, **args.merge(application: Fabricate(:application)))
    client = Fabricate(:access_token, **args.merge(resource_owner_id: nil))

    expect(described_class.matching_token_for(app, owner, scopes)).to eq(expired)
    expect(described_class.matching_token_for(app, owner.id, scopes, include_expired: false)).to eq(recent)
    expect(described_class.matching_token_for(app, nil, scopes)).to eq(client)
    expect(described_class.matching_token_for(app, 'n/a', scopes)).to be_nil
  end

  it 'hydrates only the winner and keeps the lowest ID when creation times tie', :aggregate_failures do
    allow(Doorkeeper.configuration).to receive(:token_lookup_batch_size).and_return(1)
    app = Fabricate(:application, scopes: 'read write')
    owner = Fabricate(:user)
    timestamp = 1.minute.ago.floor(6)
    args = { application: app, resource_owner_id: owner.id, created_at: timestamp, last_used_at: timestamp, last_used_ip: '192.0.2.123/24', use_refresh_token: true }
    Fabricate(:access_token, **args, scopes: 'read')
    first = Fabricate(:access_token, **args, scopes: 'write read').reload
    Fabricate(:access_token, **args, scopes: 'read write')
    scopes = Doorkeeper::OAuth::Scopes.from_string('read write')
    allow(described_class).to receive(:instantiate).and_call_original

    match = described_class.matching_token_for(app, owner, scopes)

    expect(match).to eq(first)
    expect(match.attributes).to eq(first.attributes)
    expect(match).not_to have_changes_to_save
    expect(described_class).to have_received(:instantiate).once
  end

  it 'matches configured custom attributes and distinguishes empty attributes from nil', :aggregate_failures do
    app = Fabricate(:application, scopes: 'read')
    older = Fabricate(:access_token, application: app, scopes: 'read', expires_in: 30, created_at: 2.minutes.ago)
    newer = Fabricate(:access_token, application: app, scopes: 'read', expires_in: 60, created_at: 1.minute.ago)
    scopes = Doorkeeper::OAuth::Scopes.from_string('read')
    allow(Doorkeeper.config).to receive(:custom_access_token_attributes).and_return(['expires_in'])

    expect(described_class.matching_token_for(app, nil, scopes, custom_attributes: nil)).to eq(newer)
    expect(described_class.matching_token_for(app, nil, scopes, custom_attributes: {})).to be_nil
    expect(described_class.matching_token_for(app, nil, scopes, custom_attributes: { 'expires_in' => 30 })).to eq(older)
  end

  it 'reads an existing developer token value without instantiating a credential record', :aggregate_failures do
    owner = Fabricate(:user)
    application = Fabricate(:application, owner:)
    token = Fabricate(:access_token, application:, resource_owner_id: owner.id)
    expect(described_class).not_to receive(:instantiate)

    expect(UserSecurity::DeveloperAppToken.display_value(application, owner_id: owner.id)).to eq(token.token)
  end

  describe '#revoke' do
    let(:record) { Fabricate :access_token, revoked_at: 10.days.from_now }

    it 'marks the record as revoked' do
      expect { record.revoke }
        .to change(record, :revoked_at).to(be_within(1).of(Time.now.utc))
    end
  end

  describe '#update_last_used' do
    let(:record) { Fabricate :access_token, last_used_at: nil, last_used_ip: nil }
    let(:request) { instance_double(ActionDispatch::Request, remote_ip: '1.1.1.1') }

    it 'records the request time and address' do
      expect { record.update_last_used(request) }
        .to change(record, :last_used_at).to(be_within(1).of(Time.now.utc))
        .and change(record, :last_used_ip).to(IPAddr.new('1.1.1.1'))
    end
  end
end
