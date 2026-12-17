# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityPub::Activity::Announce do
  subject { described_class.new(json, sender) }

  let(:sender)    { Fabricate(:account, followers_url: 'http://example.com/followers', uri: 'https://example.com/actor', domain: 'example.com') }
  let(:recipient) { Fabricate(:account) }
  let(:status)    { Fabricate(:status, account: recipient) }
  let(:object_json) { ActivityPub::TagManager.instance.uri_for(status) }

  let(:json) do
    {
      '@context': 'https://www.w3.org/ns/activitystreams',
      id: 'foo',
      type: 'Announce',
      actor: 'https://example.com/actor',
      object: object_json,
      to: 'http://example.com/followers',
    }.with_indifferent_access
  end

  let(:unknown_object_json) do
    {
      '@context': 'https://www.w3.org/ns/activitystreams',
      id: 'https://example.com/actor/hello-world',
      type: 'Note',
      attributedTo: 'https://example.com/actor',
      content: 'Hello world',
      to: 'http://example.com/followers',
    }
  end

  it 'does not notify or distribute a remote boost from a rolled-back transaction', :clean_committed_records, use_transactional_tests: false, aggregate_failures: true do
    original = status
    recipient.follow!(sender)
    activity = described_class.new(json, sender)
    expect(LocalNotificationWorker).not_to receive(:perform_async)
    expect(DistributionWorker).not_to receive(:perform_async)

    ApplicationRecord.transaction do
      expect(activity.perform).to have_attributes(reblog_of_id: original.id, uri: 'foo')
      expect(sender).to be_reblogged(original)
      raise ActiveRecord::Rollback
    end

    expect(sender).not_to be_reblogged(original)
    expect(original.reload.reblogs_count).to eq(0)
  end

  describe '#perform' do
    context 'when sender is followed by a local account' do
      before do
        Fabricate(:account).follow!(sender)
        stub_request(:get, 'https://example.com/actor/hello-world').to_return(body: unknown_object_json.to_json, headers: { 'Content-Type': 'application/activity+json' })
        subject.perform
      end

      context 'with known status' do
        let(:object_json) do
          ActivityPub::TagManager.instance.uri_for(status)
        end

        it 'creates a reblog by sender of status' do
          expect(sender.reblogged?(status)).to be true
        end
      end

      context 'with unknown status' do
        let(:object_json) { 'https://example.com/actor/hello-world' }

        it 'creates a reblog by sender of status' do
          reblog = Status.latest_for_account(sender.id)

          expect(reblog).to_not be_nil
          expect(reblog.reblog.text).to eq 'Hello world'
        end
      end

      context 'when self-boost of a previously unknown status with correct attributedTo' do
        let(:object_json) do
          {
            id: 'https://example.com/actor#bar',
            type: 'Note',
            content: 'Lorem ipsum',
            attributedTo: 'https://example.com/actor',
            to: 'http://example.com/followers',
          }
        end

        it 'creates a reblog by sender of status' do
          expect(sender.reblogged?(Status.latest_for_account(sender.id))).to be true
        end
      end

      context 'when self-boost of a previously unknown status with correct attributedTo, inlined Collection in audience' do
        let(:object_json) do
          {
            id: 'https://example.com/actor#bar',
            type: 'Note',
            content: 'Lorem ipsum',
            attributedTo: 'https://example.com/actor',
            to: {
              type: 'OrderedCollection',
              id: 'http://example.com/followers',
              first: 'http://example.com/followers?page=true',
            },
          }
        end

        it 'creates a reblog by sender of status' do
          expect(sender.reblogged?(Status.latest_for_account(sender.id))).to be true
        end
      end
    end

    context 'when the status belongs to a local user' do
      before do
        subject.perform
      end

      let(:object_json) do
        ActivityPub::TagManager.instance.uri_for(status)
      end

      it 'creates a reblog by sender of status' do
        expect(sender.reblogged?(status)).to be true
      end
    end

    context 'when the sender is relayed' do
      subject { described_class.new(json, sender, relayed_through_actor: relay_account) }

      let!(:relay_account) { Fabricate(:account, inbox_url: 'https://relay.example.com/inbox', domain: 'relay.example.com') }
      let!(:relay) { Fabricate(:relay, inbox_url: 'https://relay.example.com/inbox', account: relay_account) }

      let(:object_json) { 'https://example.com/actor/hello-world' }

      before do
        stub_request(:get, 'https://example.com/actor/hello-world').to_return(body: unknown_object_json.to_json, headers: { 'Content-Type': 'application/activity+json' })
      end

      context 'when the relay is enabled' do
        before do
          relay.update(state: :accepted)
          subject.perform
        end

        it 'fetches the remote status' do
          expect(a_request(:get, 'https://example.com/actor/hello-world')).to have_been_made
          expect(Posting::FederatedUri.find('https://example.com/actor/hello-world').text).to eq 'Hello world'
        end
      end

      context 'when another bidirectional relay is enabled' do
        before do
          Fabricate(:relay, state: :accepted)
          subject.perform
        end

        it 'does not treat the forwarding actor as an enabled relay' do
          expect(a_request(:get, 'https://example.com/actor/hello-world')).to_not have_been_made
          expect(Posting::FederatedUri.find('https://example.com/actor/hello-world')).to be_nil
        end
      end

      context 'when the relay is disabled' do
        before do
          subject.perform
        end

        it 'does not fetch the remote status' do
          expect(a_request(:get, 'https://example.com/actor/hello-world')).to_not have_been_made
          expect(Posting::FederatedUri.find('https://example.com/actor/hello-world')).to be_nil
        end

        it 'does not create anything' do
          expect(Status.kept_count_for_account(sender.id)).to eq 0
        end
      end
    end

    context 'when the sender has no relevance to local activity' do
      before do
        subject.perform
      end

      let(:object_json) do
        {
          id: 'https://example.com/actor#bar',
          type: 'Note',
          content: 'Lorem ipsum',
          to: 'http://example.com/followers',
          attributedTo: 'https://example.com/actor',
        }
      end

      it 'does not create anything' do
        expect(Status.kept_count_for_account(sender.id)).to eq 0
      end
    end
  end
end
