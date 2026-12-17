# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityPub::FetchAllRepliesService do
  subject { described_class.new }

  let(:actor)          { Fabricate(:account, domain: 'example.com', uri: 'http://example.com/account') }
  let(:status)         { Fabricate(:status, account: actor) }
  let(:collection_uri) { 'http://example.com/replies/1' }

  let(:items) do
    %w(
      http://example.com/self-reply-1
      http://example.com/self-reply-2
      http://example.com/self-reply-3
      http://other.com/other-reply-1
      http://other.com/other-reply-2
      http://other.com/other-reply-3
      http://example.com/self-reply-4
      http://example.com/self-reply-5
      http://example.com/self-reply-6
    )
  end

  let(:payload) do
    {
      '@context': 'https://www.w3.org/ns/activitystreams',
      type: 'Collection',
      id: collection_uri,
      items: items,
    }.with_indifferent_access
  end

  describe '#call' do
    it 'fetches more than the default maximum and from multiple domains' do
      allow(FetchReplyWorker).to receive(:push_bulk)

      subject.call(status.uri, payload)

      expect(FetchReplyWorker).to have_received(:push_bulk).with(
        %w(
          http://example.com/self-reply-1
          http://example.com/self-reply-2
          http://example.com/self-reply-3
          http://other.com/other-reply-1
          http://other.com/other-reply-2
          http://other.com/other-reply-3
          http://example.com/self-reply-4
          http://example.com/self-reply-5
          http://example.com/self-reply-6
        )
      )
    end

    context 'with a recent status' do
      before do
        Fabricate(:status, uri: 'http://example.com/self-reply-2', fetched_replies_at: 1.second.ago, local: false)
      end

      it 'skips statuses that have been updated recently' do
        allow(FetchReplyWorker).to receive(:push_bulk)

        subject.call(status.uri, payload)

        expect(FetchReplyWorker).to have_received(:push_bulk).with(
          %w(
            http://example.com/self-reply-1
            http://example.com/self-reply-3
            http://other.com/other-reply-1
            http://other.com/other-reply-2
            http://other.com/other-reply-3
            http://example.com/self-reply-4
            http://example.com/self-reply-5
            http://example.com/self-reply-6
          )
        )
      end
    end

    context 'with an old status' do
      before do
        Fabricate(:status, uri: 'http://other.com/other-reply-1', fetched_replies_at: 1.year.ago, created_at: 1.year.ago, account: actor)
      end

      it 'updates the time that fetched statuses were last fetched' do
        allow(FetchReplyWorker).to receive(:push_bulk)

        subject.call(status.uri, payload)

        expect(Posting::FederatedUri.find('http://other.com/other-reply-1').fetched_replies_at).to be >= 1.minute.ago
      end
    end

    context 'with a discarded parent' do
      it 'does not expand the collection with replies to the discarded parent' do
        Fabricate(:status, account: actor, in_reply_to_id: status.id, uri: 'http://example.com/stored-reply', created_at: 1.year.ago)
        status.discard!

        expect(subject.call(status.uri, payload)).to eq [items, 1]
      end
    end

    context 'with a nil parent URI' do
      it 'expands only the newest kept parent without a URI' do
        local_actor = Fabricate(:account)
        older, kept, discarded = Fabricate.times(3, :status, account: local_actor)
        # Local posts get a URI on create; exercise legacy rows that still lack one.
        [older, kept, discarded].each { |parent| StatusFixture.write_row(parent, uri: nil) }
        discarded.discard!
        old_reply = Fabricate(:status, account: actor, in_reply_to_id: older.id, uri: 'http://example.com/older-reply', created_at: 1.year.ago)
        kept_reply = Fabricate(:status, account: actor, in_reply_to_id: kept.id, uri: 'http://example.com/kept-reply', created_at: 1.year.ago)
        discarded_reply = Fabricate(:status, account: actor, in_reply_to_id: discarded.id, uri: 'http://example.com/discarded-reply', created_at: 1.year.ago)

        expect(subject.call(nil, payload)).to eq [items + [kept_reply.uri], 1]
        expect(old_reply.reload.fetched_replies_at).to be_nil
        expect(discarded_reply.reload.fetched_replies_at).to be_nil
      end
    end

    context 'with a non-string parent URI argument' do
      it 'uses the newest kept match from a local array lookup without fetching or enqueuing' do
        older_uri = status.uri
        newest = Fabricate(:status, account: actor, uri: 'http://example.com/second-parent')
        discarded = Fabricate(:status, account: actor, uri: 'http://example.com/discarded-parent')
        discarded.discard!
        reply = Fabricate(:status, account: actor, in_reply_to_id: newest.id, uri: 'http://example.com/stored-reply', created_at: 1.year.ago)
        subject.instance_variable_set(:@status_uri, [older_uri, newest.uri, discarded.uri])

        expect(subject.send(:filter_replies, [])).to eq [reply.uri]
      end
    end

    context 'with unsubscribed replies' do
      before do
        remote_actor = Fabricate(:account, domain: 'other.com', uri: 'http://other.com/account')
        # reply not in the collection from the remote instance, but we know about anyway without anyone following the account
        Fabricate(:status, account: remote_actor, in_reply_to_id: status.id, uri: 'http://other.com/account/unsubscribed', fetched_replies_at: 1.year.ago, created_at: 1.year.ago)
      end

      it 'updates the unsubscribed replies' do
        allow(FetchReplyWorker).to receive(:push_bulk)

        subject.call(status.uri, payload)

        expect(FetchReplyWorker).to have_received(:push_bulk).with(
          %w(
            http://example.com/self-reply-1
            http://example.com/self-reply-2
            http://example.com/self-reply-3
            http://other.com/other-reply-1
            http://other.com/other-reply-2
            http://other.com/other-reply-3
            http://example.com/self-reply-4
            http://example.com/self-reply-5
            http://example.com/self-reply-6
            http://other.com/account/unsubscribed
          )
        )
      end
    end
  end
end
