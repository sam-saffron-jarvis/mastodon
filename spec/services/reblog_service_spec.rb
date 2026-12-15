# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ReblogService do
  let(:alice)  { Fabricate(:account, username: 'alice') }

  context 'when creates a reblog with appropriate visibility' do
    subject { described_class.new }

    let(:visibility)        { :public }
    let(:reblog_visibility) { :public }
    let(:status)            { Fabricate(:status, account: alice, visibility: visibility) }

    before do
      subject.call(alice, status, visibility: reblog_visibility)
    end

    describe 'boosting privately' do
      let(:reblog_visibility) { :private }

      it 'reblogs privately' do
        expect(status.reblogs.first.visibility).to eq 'private'
      end
    end

    describe 'public reblogs of private toots should remain private' do
      let(:visibility)        { :private }
      let(:reblog_visibility) { :public }

      it 'reblogs privately' do
        expect(status.reblogs.first.visibility).to eq 'private'
      end
    end
  end

  context 'when the reblogged status is discarded in the meantime' do
    let(:status) { Fabricate(:status, account: alice, visibility: :public, text: 'discard-status-text') }

    it 'refuses a discard after validation and rolls back the draft conversation' do
      target_id = status.id
      conversations = Conversation.count
      # Inject the race at the actual guard. Installing a missing :save
      # callback in an around hook also stranded the Rails fixture transaction.
      expect(StatusGraphQueries::LockKeptReblogTarget).to receive(:call).with(anything, id: target_id).once.and_wrap_original do |guard, db, **binds|
        expect(StatusGraphQueries::DiscardStatus.variant.call(db, id: target_id, deleted_at: Time.current.utc)).to eq(1)
        guard.call(db, **binds)
      end

      expect { subject.call(alice, status) }.to raise_error(Mastodon::Persistence::InvalidForeignKey, /reblog_of_id/)
      expect(Conversation.count).to eq(conversations)
      expect(status.reload).not_to be_discarded
      expect(status.reblogs).to be_empty
    end
  end

  context 'with ActivityPub' do
    subject { described_class.new }

    let(:bob)    { Fabricate(:account, username: 'bob', protocol: :activitypub, domain: 'example.com', inbox_url: 'http://example.com/inbox') }
    let(:status) { Fabricate(:status, account: bob) }

    before do
      stub_request(:post, bob.inbox_url)
      allow(ActivityPub::DistributionWorker).to receive(:perform_async)
      subject.call(alice, status)
    end

    it 'creates a reblog' do
      expect(status.reblogs.count).to eq 1
    end

    describe 'after_create_commit :store_uri' do
      it 'keeps consistent reblog count' do
        expect(status.reblogs.count).to eq 1
      end
    end

    it 'distributes to followers' do
      expect(ActivityPub::DistributionWorker).to have_received(:perform_async)
    end
  end
end
