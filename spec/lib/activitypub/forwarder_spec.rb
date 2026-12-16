# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityPub::Forwarder do
  subject { described_class.new(account, payload, status) }

  let(:account) { Fabricate(:account) }
  let(:remote_account) { Fabricate(:account, domain: 'example.com') }
  let(:status) { Fabricate(:status, account: remote_account) }

  let(:signature) { { type: 'RsaSignature2017', signatureValue: 'foo' } }
  let(:payload) do
    {
      '@context': [
        'https://www.w3.org/ns/activitystreams',
        'https://w3id.org/security/v1',
      ],
      signature: signature,
      type: 'Delete',
      object: ActivityPub::TagManager.instance.uri_for(status),
    }.deep_stringify_keys
  end

  describe '#forwardable?' do
    context 'when payload has an inline Linked-Data signature' do
      it 'returns true' do
        expect(subject.forwardable?).to be true
      end
    end

    context 'when payload has an inline FEP-8b32 proof' do
      let(:payload) do
        {
          '@context': [
            'https://www.w3.org/ns/activitystreams',
            'https://w3id.org/security/data-integrity/v2',
          ],
          type: 'Delete',
          object: ActivityPub::TagManager.instance.uri_for(status),
          proof: {
            '@context': [
              'https://www.w3.org/ns/activitystreams',
              'https://w3id.org/security/data-integrity/v2',
            ],
            type: 'DataIntegrityProof',
            cryptosuite: 'eddsa-jcs-2022',
            verificationMethod: '...',
            proofPurpose: 'assertionMethod',
            proofValue: '...',
            created: '2023-02-24T23:36:38Z',
          },
        }.deep_stringify_keys
      end

      it 'returns true' do
        expect(subject.forwardable?).to be true
      end
    end

    context 'when payload has an no inlined signature' do
      let(:signature) { nil }

      it 'returns true' do
        expect(subject.forwardable?).to be false
      end
    end
  end

  describe '#forward!' do
    let(:account) { remote_account }
    let(:alice) { Fabricate(:account) }
    let(:bob) { Fabricate(:account) }
    let(:eve) { Fabricate(:account, domain: 'remote1.example.com', inbox_url: 'https://remote1.example.com/users/eve/inbox', protocol: :activitypub) }
    let(:mallory) { Fabricate(:account, domain: 'remote2.example.com', inbox_url: 'https://remote2.example.com/users/mallory/inbox', protocol: :activitypub) }

    before do
      Status.new(account: alice, reblog: status).tap(&:save!)
      Fabricate(:quote, status: Fabricate(:status, account: bob), quoted_status: status, state: :accepted)

      eve.follow!(alice)
      mallory.follow!(bob)
    end

    it 'correctly forwards to expected remote followers' do
      expect { subject.forward! }
        .to enqueue_sidekiq_job(ActivityPub::LowPriorityDeliveryWorker).with(payload.to_json, alice.id, eve.preferred_inbox_url)
        .and enqueue_sidekiq_job(ActivityPub::LowPriorityDeliveryWorker).with(payload.to_json, alice.id, mallory.preferred_inbox_url)
    end

    it 'prefers and deduplicates shared inboxes and excludes the sender, unrelated and unavailable domains', :aggregate_failures do
      shared = 'https://shared.example.com/inbox'
      eve.update!(shared_inbox_url: shared)
      mallory.update!(shared_inbox_url: shared)
      remote_account.update!(protocol: :activitypub)
      remote_account.follow!(alice)
      unavailable = Fabricate(:remote_account, domain: 'unavailable.example.com', protocol: :activitypub)
      unavailable.follow!(alice)
      UnavailableDomain.create!(domain: unavailable.domain)
      Rails.cache.delete('unavailable_domains')
      Fabricate(:remote_account, protocol: :activitypub)

      ActivityPub::LowPriorityDeliveryWorker.clear
      subject.forward!

      jobs = ActivityPub::LowPriorityDeliveryWorker.jobs.map { |job| job.fetch('args') }
      expect(jobs.size).to eq(1)
      serialized, signer, inbox = jobs.sole
      expect(JSON.parse(serialized)).to eq(JSON.parse(payload.to_json))
      expect(signer).to eq(alice.id)
      expect(inbox).to eq(shared)
    ensure
      Rails.cache.delete('unavailable_domains')
    end
  end
end
