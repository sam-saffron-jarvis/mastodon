# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Keypair do
  describe '#keypair' do
    let(:keypair) { Fabricate(:keypair) }

    it 'returns an RSA key pair' do
      expect(keypair.keypair).to be_instance_of OpenSSL::PKey::RSA
    end
  end

  describe '#account' do
    it 'loads the owner once, invalidates when the foreign key changes, and resets on reload' do
      owner = Fabricate(:account)
      other = Fabricate(:account)
      keypair = Fabricate(:keypair, account: owner).reload

      reads = capture_notifications('sql.qsql') do
        expect(keypair.account).to eq(owner)
        expect(keypair.actor).to eq(owner)
      end
      expect(reads.count { |event| event.payload[:label] == 'AccountQueries::Find' }).to eq(1)

      keypair.account_id = other.id
      expect(keypair.account).to eq(other)
      expect(keypair.reload.account).to eq(owner)
    end

    it 'caches a missing owner until the foreign key changes' do
      owner = Fabricate(:account)
      keypair = described_class.new(account_id: -1)

      reads = capture_notifications('sql.qsql') do
        expect(keypair.account).to be_nil
        expect(keypair.actor).to be_nil
      end
      expect(reads.count { |event| event.payload[:label] == 'AccountQueries::Find' }).to eq(1)

      keypair.account_id = owner.id
      expect(keypair.account).to eq(owner)
    end

    it 'uses the assigned owner without reading it again' do
      owner = Fabricate(:account)
      keypair = described_class.new(account: owner)

      reads = capture_notifications('sql.qsql') do
        expect(keypair.account).to equal(owner)
      end
      expect(reads).to be_empty
    end
  end

  describe '#full_uri' do
    let(:keypair) { Fabricate(:keypair, account: account) }

    context 'with a remote account' do
      let(:account) { Fabricate(:remote_account) }

      it 'returns an HTTP URI equals to the stored URI' do
        expect(keypair.full_uri)
          .to start_with('https://')
          .and eq(keypair.uri)
      end
    end

    context 'with a local account' do
      let(:account) { Fabricate(:account) }

      it 'returns an HTTP URI starting with the account URI' do
        expect(keypair.full_uri)
          .to start_with(ActivityPub::TagManager.instance.uri_for(account))
      end
    end
  end

  describe 'from_keyid' do
    context 'when a key with the given key ID exists' do
      let(:account) { Fabricate(:account, domain: 'example.com') }
      let(:keypair) { Fabricate(:keypair, account: account) }

      it 'returns the expected Keypair' do
        expect(described_class.from_keyid(keypair.uri))
          .to eq keypair
      end
    end

    context 'when no key with the expected key ID exists but there is an account with the same ID and a legacy key' do
      let(:account) { Fabricate(:account, domain: 'example.com', legacy_keypair: true) }
      let(:keyid) { "#{ActivityPub::TagManager.instance.uri_for(account)}#main-rsa-key" }

      it 'returns the expected Keypair' do
        expect(described_class.from_keyid(keyid))
          .to have_attributes(
            account: account,
            type: 'rsa',
            uri: keyid
          )
      end
    end

    context 'when no key with the expected key ID exists but there is an account with the same ID and no key' do
      let(:account) { Fabricate(:account, domain: 'example.com') }
      let(:keyid) { "#{ActivityPub::TagManager.instance.uri_for(account)}#main-rsa-key" }

      it 'returns nil' do
        expect(described_class.from_keyid(keyid))
          .to be_nil
      end
    end

    context 'when no key with the expected key ID exists and no matching account exists' do
      let(:keyid) { 'https://example.com/alice#main-key' }

      it 'returns nil' do
        expect(described_class.from_keyid(keyid))
          .to be_nil
      end
    end
  end

  describe '.discard_unpublished_keys' do
    it 'deletes only stale keys of the selected actor, including when no keys are published' do
      actor = Fabricate(:account, domain: 'example.org')
      advertised = Fabricate(:keypair, account: actor)
      Fabricate(:keypair, account: actor)
      foreign = Fabricate(:keypair, account: Fabricate(:account, domain: 'example.net'))

      described_class.discard_unpublished_keys(actor.id, [advertised.uri])

      expect(described_class.for_account(actor.id)).to contain_exactly(advertised)
      expect(described_class.find(foreign.id)).to eq(foreign)

      described_class.discard_unpublished_keys(actor.id, [])

      expect(described_class.for_account(actor.id)).to be_empty
      expect(described_class.find(foreign.id)).to eq(foreign)
    end
  end

  describe '.first_usable_for_account' do
    it 'chooses the oldest usable key for that account, not an expired, revoked or foreign key', :aggregate_failures do
      other = Fabricate(:keypair, account: Fabricate(:account, domain: 'example.com'))
      actor = Fabricate(:account, domain: 'example.net', keypairs: [])
      Fabricate(:keypair, account: actor, expires_at: 1.minute.ago)
      Fabricate(:keypair, account: actor, revoked: true)
      available = Fabricate(:keypair, account: actor)
      Fabricate(:keypair, account: actor)

      expect(described_class.first_usable_for_account(actor.id, type: :rsa)).to eq(available)
      expect(described_class.first_usable_for_account(actor.id, type: :ed25519)).to be_nil
      expect(described_class.find_owned_by_uri(other.account_id, other.uri)).to eq(other)
      expect(described_class.find_owned_by_uri(actor.id, other.uri)).to be_nil
    end
  end
end
