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
      expect(Reblogs::Queries::LockKeptTarget).to receive(:call).with(anything, id: target_id).once.and_wrap_original do |guard, db, **binds|
        expect(StatusGraphQueries::DiscardStatus.variant.call(db, id: target_id, deleted_at: Time.current.utc)).to eq(1)
        guard.call(db, **binds)
      end

      expect { subject.call(alice, status) }.to raise_error(Mastodon::Persistence::InvalidForeignKey, /reblog_of_id/)
      expect(Conversation.count).to eq(conversations)
      expect(status.reload).not_to be_discarded
      expect(status.reblogs).to be_empty
    end
  end

  context 'with committed records', :clean_committed_records, use_transactional_tests: false, feature: :fasp do
    let(:original) { Fabricate(:status) }

    it 'does not charge twice or repeat lifecycle jobs on an existing boost', :aggregate_failures do
      original
      boost = nil
      ApplicationRecord.transaction do
        boost = subject.call(alice, original, with_rate_limit: true)
        expect(subject.call(alice, original, with_rate_limit: true).id).to eq(boost.id)
        expect(original.reload.reblogs_count).to eq(0)
        expect(alice.reload.statuses_count).to eq(0)
        expect(remaining).to eq('299')
        expect_no_boost_jobs(boost)
      end

      expect(original.reload.reblogs_count).to eq(1)
      expect(alice.reload.statuses_count).to eq(1)
      expect(Fasp::AnnounceContentLifecycleEventWorker).to have_enqueued_sidekiq_job(boost.uri, 'new').once
      expect(Fasp::AnnounceTrendWorker).to have_enqueued_sidekiq_job(original.id, 'reblog').once
      expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.created', 'Status', boost.id).once
      expect(DistributionWorker).to have_enqueued_sidekiq_job(boost.id).once
      expect(ActivityPub::DistributionWorker).to have_enqueued_sidekiq_job(boost.id).once
      expect(LocalNotificationWorker).to have_enqueued_sidekiq_job(original.account_id, boost.id, 'Status', 'reblog').once
      expect(remaining).to eq('299')
    end

    it 'rolls back the conversation and quota without touching counters or emitting boost effects', :aggregate_failures do
      original
      alice
      conversations = Conversation.count
      boost = nil
      ApplicationRecord.transaction do
        boost = subject.call(alice, original, with_rate_limit: true)
        expect(original.reload.reblogs_count).to eq(0)
        expect(remaining).to eq('299')
        expect_no_boost_jobs(boost)
        raise ActiveRecord::Rollback
      end

      expect(Conversation.count).to eq(conversations)
      expect(Reblogs::Persistence.find_owned(alice.id, original.id)).to be_nil
      expect(original.reload.reblogs_count).to eq(0)
      expect(alice.reload.statuses_count).to eq(0)
      expect(remaining).to eq('300')
      expect_no_boost_jobs(boost)
    end

    it 'does not retry, compensate or dispatch after a lost boost COMMIT reply', :aggregate_failures do
      original
      alice
      expect(StatusGraphQueries::InsertStatus).to receive(:call).once.and_call_original
      allow(ApplicationRecord.lease_connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
        commit.call
        raise ActiveRecord::ConnectionFailed, 'lost boost COMMIT reply'
      end

      expect { subject.call(alice, original, with_rate_limit: true) }.to raise_error(ActiveRecord::ConnectionFailed, 'lost boost COMMIT reply')
      boost = Reblogs::Persistence.find_owned(alice.id, original.id)
      expect(boost).to have_attributes(account_id: alice.id, reblog_of_id: original.id, uri: nil)
      expect(original.reload.reblogs_count).to eq(0)
      expect(alice.reload.statuses_count).to eq(0)
      expect(remaining).to eq('299')
      expect_no_boost_jobs(boost)
    end

    it 'keeps the committed boost, account increment, and webhook when the related counter fails', :aggregate_failures do
      original
      alice
      conversations = Conversation.count
      expect(StatusGraphQueries::IncrementStatusStatCount).to receive(:call).with(anything, status_id: original.id, replies_delta: 0, reblogs_delta: 1).once.and_wrap_original do |_increment, db, **|
        db.pg.exec('SELECT 1 / 0').clear
      end

      expect { subject.call(alice, original, with_rate_limit: true) }.to raise_error(PG::DivisionByZero)
      boost = Reblogs::Persistence.find_owned(alice.id, original.id)
      expect(boost).to have_attributes(account_id: alice.id, reblog_of_id: original.id, uri: nil)
      expect(Conversation.count).to eq(conversations + 1)
      expect(alice.reload.statuses_count).to eq(1)
      expect(original.reload.reblogs_count).to eq(0)
      expect(remaining).to eq('299')
      expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.created', 'Status', boost.id).once
      expect(Fasp::AnnounceTrendWorker).not_to have_enqueued_sidekiq_job(original.id, 'reblog')
      expect(DistributionWorker).not_to have_enqueued_sidekiq_job(boost.id)
      expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(boost.id)
      expect(LocalNotificationWorker).not_to have_enqueued_sidekiq_job(original.account_id, boost.id, 'Status', 'reblog')
    end

    def remaining
      RateLimiter.new(alice, family: :statuses).to_headers.fetch('X-RateLimit-Remaining')
    end

    def expect_no_boost_jobs(boost)
      expect(Fasp::AnnounceContentLifecycleEventWorker).not_to have_enqueued_sidekiq_job(boost.uri, 'new')
      expect(Fasp::AnnounceTrendWorker).not_to have_enqueued_sidekiq_job(original.id, 'reblog')
      expect(TriggerWebhookWorker).not_to have_enqueued_sidekiq_job('status.created', 'Status', boost.id)
      expect(DistributionWorker).not_to have_enqueued_sidekiq_job(boost.id)
      expect(ActivityPub::DistributionWorker).not_to have_enqueued_sidekiq_job(boost.id)
      expect(LocalNotificationWorker).not_to have_enqueued_sidekiq_job(original.account_id, boost.id, 'Status', 'reblog')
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
