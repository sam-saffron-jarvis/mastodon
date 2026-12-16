# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Doorkeeper::AccessGrant do
  it 'refreshes a locked grant in one query without exposing unknown projection fields', :aggregate_failures do
    grant = Fabricate(:access_grant, scopes: 'read')
    stale = described_class.find(grant.id)
    grant.update!(scopes: 'write')
    stale.redirect_uri = 'https://example.com/old'

    events = capture_notifications('sql.qsql') { stale.transaction { stale.lock! } }

    expect(events.map { |event| event.payload[:label] }).to eq(['DoorkeeperQueries::AccessGrantQueries::FindForUpdate'])
    expect(stale).not_to be_changed
    expect(stale.attributes).to include('scopes' => 'write', 'redirect_uri' => grant.redirect_uri)
    expect(described_class.instantiate(id: grant.id, unknown_projection: true).attributes).not_to include('unknown_projection')
  end

  it 'does not undo a grant revocation when a stale copy is edited', :aggregate_failures do
    grant = Fabricate(:access_grant)
    stale = described_class.find(grant.id)
    grant.revoke
    revoked_at = grant.reload.revoked_at

    stale.update!(expires_in: 30.minutes)

    expect(grant.reload).to have_attributes(expires_in: 30.minutes, revoked_at: revoked_at)
    expect(grant).to be_revoked
  end

  describe 'Validations' do
    subject { Fabricate :access_grant }

    it { is_expected.to validate_presence_of(:application_id) }
    it { is_expected.to validate_presence_of(:expires_in) }
    it { is_expected.to validate_presence_of(:redirect_uri) }
    it { is_expected.to validate_presence_of(:token) }
  end

  describe '.purge_expired_and_revoked' do
    it 'removes expired grants in bounded batches, preserving the deadline itself' do
      freeze_time do
        stub_const('Doorkeeper::AccessGrant::VACUUM_BATCH_SIZE', 1)
        current = Fabricate(:access_grant, expires_in: 10.hours)
        boundary = Fabricate(:access_grant, created_at: 5.minutes.ago, expires_in: 5.minutes)
        expired = Array.new(2) { Fabricate(:access_grant, created_at: 10.minutes.ago, expires_in: 5.minutes) }

        described_class.purge_expired_and_revoked
        expired.each { |grant| expect { grant.reload }.to raise_error(Mastodon::Persistence::RecordNotFound) }
        expect(current.reload).to be_persisted
        expect(boundary.reload).to be_persisted
      end
    end

    it 'removes revocations only after the revocation time' do
      freeze_time do
        revoked = Fabricate(:access_grant, revoked_at: 10.minutes.ago)
        future = Fabricate(:access_grant, revoked_at: 10.minutes.from_now)
        boundary = Fabricate(:access_grant, revoked_at: Time.current)
        described_class.purge_expired_and_revoked
        expect { revoked.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
        expect(future.reload).to be_persisted
        expect(boundary.reload).to be_persisted
      end
    end
  end

  it 'revokes all grants for the selected owner, not another user of that application' do
    grant = Fabricate(:access_grant)
    sibling = Fabricate(:access_grant, resource_owner_id: grant.resource_owner_id, revoked_at: 1.day.from_now)
    foreign = Fabricate(:access_grant, application: grant.application)
    described_class.revoke_for_owner!(grant.resource_owner_id)
    expect(grant.reload).to be_revoked
    expect(sibling.reload.revoked_at).to be <= Time.current
    expect(foreign.reload).not_to be_revoked
  end
end
