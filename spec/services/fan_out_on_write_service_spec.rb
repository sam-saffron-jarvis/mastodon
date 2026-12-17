# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FanOutOnWriteService do
  include NotificationFixtureHelpers

  subject { described_class.new }

  let(:last_active_at) { Time.now.utc }
  let(:status) { Fabricate(:status, account: alice, visibility: visibility, text: 'Hello @bob @eve #hoge') }

  let!(:alice) { Fabricate(:user, current_sign_in_at: last_active_at).account }
  let!(:bob)   { Fabricate(:user, current_sign_in_at: last_active_at, account_attributes: { username: 'bob' }).account }
  let!(:tom)   { Fabricate(:user, current_sign_in_at: last_active_at).account }
  let!(:eve)   { Fabricate(:user, current_sign_in_at: last_active_at, account_attributes: { username: 'eve' }).account }

  before do
    bob.follow!(alice)
    tom.follow!(alice)

    ProcessMentionsService.new.call(status)
    ProcessHashtagsService.new.call(status)

    Fabricate(:media_attachment, status: status, account: alice)

    allow(redis).to receive(:publish)
  end

  def home_feed_of(account)
    HomeFeed.new(account).kept_rows(10).map(&:id)
  end

  context 'when status account is suspended' do
    let(:visibility) { 'public' }

    before { AccountLifecycle::Availability.suspend!(alice) }

    it 'does not execute or broadcast' do
      expect(subject.call(status))
        .to be_nil
      expect_no_broadcasting
    end
  end

  context 'when status is public' do
    let(:visibility) { 'public' }

    it 'adds status to home feed of author and followers and broadcasts', :inline_jobs do
      expect { subject.call(status) }
        .to change { stored_notification_count(bob) }.by(1)
        .and change { stored_notification_count(eve) }.by(1)

      expect(status.id)
        .to be_in(home_feed_of(alice))
        .and be_in(home_feed_of(bob))
        .and be_in(home_feed_of(tom))

      expected_payload = { event: 'update', payload: include(id: status.id.to_s, created_at: status.created_at.iso8601(3), content: /<p>Hello/) }

      expect(redis)
        .to have_received(:publish).with('timeline:hashtag:hoge', match_json_values(expected_payload))
      expect(redis)
        .to have_received(:publish).with('timeline:hashtag:hoge:local', match_json_values(expected_payload))
      expect(redis)
        .to have_received(:publish).with('timeline:public', match_json_values(expected_payload))
      expect(redis)
        .to have_received(:publish).with('timeline:public:local', match_json_values(expected_payload))
      expect(redis)
        .to have_received(:publish).with('timeline:public:media', match_json_values(expected_payload))
    end

    it 'fans out only to recently active local followers, in account order across batches', :aggregate_failures do
      stub_const('FanOutOnWriteService::BATCH_SIZE', 1)
      inactive = Fabricate(:user, current_sign_in_at: User::Activity::ACTIVE_DURATION.ago - 1.day).account
      remote = Fabricate(:remote_account)
      inactive.follow!(alice)
      remote.follow!(alice)

      subject.call(status)

      jobs = FeedInsertWorker.jobs.pluck('args').select { |_, _, timeline| timeline == 'home' }
      expect(jobs).to eq([bob.id, tom.id].sort.map { |id| [status.id, id, 'home', { 'update' => nil }] })
    end

    it 'enqueues only active local mentions, in mention order across batches', :aggregate_failures do
      stub_const('FanOutOnWriteService::BATCH_SIZE', 1)
      silent = Fabricate(:mention, status:, silent: true)
      remote = Fabricate(:mention, status:, account: Fabricate(:remote_account))
      active = status.active_mentions.to_a.reject { |mention| mention.id == remote.id }.sort_by(&:id)

      subject.call(status, silenced_account_ids: [eve.id])

      expected = active.map do |mention|
        payload = [mention.account_id, mention.id, 'Mention', 'mention']
        mention.account_id == eve.id ? payload << { 'silenced' => true } : payload
      end
      expect(expected.size).to eq(2)
      expect(LocalNotificationWorker.jobs.pluck('args')).to eq(expected)
      expect(LocalNotificationWorker).not_to have_enqueued_sidekiq_job(silent.account_id, silent.id, 'Mention', 'mention')
    end

    it 'pushes ordered list batches and sees a newly eligible ID in the next batch', :aggregate_failures do
      # Seed the relation directly to exercise over a thousand deliveries without
      # fabricating dozens of list owners or running any nested jobs.
      seed_self_lists(alice.id, 1, 1_001)
      batches = []
      allow(FeedInsertWorker).to receive(:push_bulk) do |rows, &arguments|
        jobs = rows.map(&arguments)
        next unless jobs.first&.fetch(2) == 'list'

        batches << jobs
        seed_self_lists(alice.id, 1_002, 1_002) if batches.one?
      end

      subject.call(status)

      expect(batches.map(&:size)).to eq([1_000, 2])
      expect(batches.flatten(1)).to eq((1..1_002).map { |id| [status.id, id, 'list', { 'update' => nil }] })
    end

    context 'with silenced_account_ids' do
      it 'calls LocalNotificationWorker with the expected arguments' do
        expect { subject.call(status, silenced_account_ids: [eve.id]) }
          .to enqueue_sidekiq_job(LocalNotificationWorker).with(bob.id, anything, 'Mention', 'mention')
          .and enqueue_sidekiq_job(LocalNotificationWorker).with(eve.id, anything, 'Mention', 'mention', { 'silenced' => true })
      end
    end
  end

  context 'when status is limited' do
    let(:visibility) { 'limited' }

    it 'adds status to home feed of author and mentioned followers and does not broadcast', :inline_jobs do
      subject.call(status)

      expect(status.id)
        .to be_in(home_feed_of(alice))
        .and be_in(home_feed_of(bob))
      expect(status.id)
        .to_not be_in(home_feed_of(tom))

      expect_no_broadcasting
    end
  end

  context 'when a follower is silently mentioned on a limited post' do
    let(:visibility) { 'limited' }

    it 'delivers the feed item without sending the silent mention a notification', :aggregate_failures do
      silent = Fabricate(:mention, status:, account: tom, silent: true)

      subject.call(status)

      expect(FeedInsertWorker).to have_enqueued_sidekiq_job(status.id, tom.id, 'home', { 'update' => nil })
      expect(LocalNotificationWorker).not_to have_enqueued_sidekiq_job(tom.id, silent.id, 'Mention', 'mention')
    end
  end

  context 'when status is private' do
    let(:visibility) { 'private' }

    it 'adds status to home feed of author and followers and does not broadcast', :inline_jobs do
      subject.call(status)

      expect(status.id)
        .to be_in(home_feed_of(alice))
        .and be_in(home_feed_of(bob))
        .and be_in(home_feed_of(tom))

      expect_no_broadcasting
    end
  end

  context 'when status is direct' do
    let(:visibility) { 'direct' }

    it 'is added to the home feed of its author and mentioned followers and does not broadcast', :inline_jobs do
      subject.call(status)

      expect(status.id)
        .to be_in(home_feed_of(alice))
        .and be_in(home_feed_of(bob))
      expect(status.id)
        .to_not be_in(home_feed_of(tom))

      expect_no_broadcasting
    end

    context 'when handling status updates' do
      before do
        subject.call(status)

        Posting::History.record!(status, at_time: status.created_at, rate_limit: false)
        status.text = 'Hello @bob @eve #hoge (edited)'
        Posting::Revision.commit!(status)
        Posting::History.record!(status, account_id: status.account_id)

        redis.set("subscribed:timeline:#{eve.id}:notifications", '1')
      end

      it 'pushes the update to mentioned users through the notifications streaming channel' do
        subject.call(status, update: true)
        expect(PushUpdateWorker).to have_enqueued_sidekiq_job(anything, status.id, "timeline:#{eve.id}:notifications", { 'update' => true })
      end
    end
  end

  def seed_self_lists(account_id, first, last)
    ApplicationRecord.lease_connection.raw_connection.exec_params(<<~SQL, [account_id, first, last]).clear
      WITH inserted AS (
        INSERT INTO lists (id, account_id, created_at, updated_at)
        SELECT id, $1::bigint, now(), now()
        FROM generate_series($2::bigint, $3::bigint) id
        ORDER BY id DESC
        RETURNING id
      )
      INSERT INTO list_accounts (list_id, account_id)
      SELECT id, $1 FROM inserted
    SQL
  end

  def expect_no_broadcasting
    expect(redis)
      .to_not have_received(:publish)
      .with('timeline:hashtag:hoge', anything)
    expect(redis)
      .to_not have_received(:publish)
      .with('timeline:public', anything)
  end
end
