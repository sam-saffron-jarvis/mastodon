# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Immediate posting effects', :clean_committed_records, use_transactional_tests: false do
  let(:account) { Fabricate(:account) }
  let(:service) { PostStatusService.new }

  it 'commits the post and conversation before the webhook, then sets URI and counters before distribution', :aggregate_failures do
    account
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', kind_of(Integer)).ordered.and_wrap_original do |enqueue, event, model, id|
      expect(ApplicationRecord.current_transaction).not_to be_open
      on_separate_database_connection(ApplicationRecord) do
        status = Status.find(id)
        expect(status.conversation.parent_status_id).to eq(id)
        expect(status.uri).to be_nil
        expect(Account.find(account.id).statuses_count).to eq(0)
      end
      enqueue.call(event, model, id)
    end
    expect(LinkCrawlWorker).to receive(:perform_async).with(kind_of(Integer)).once.ordered.and_call_original
    expect(DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).once.ordered.and_call_original
    expect(ActivityPub::DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).once.ordered.and_call_original

    status = publish(text: '  Plain public post  ')

    expect(status.reload).to have_attributes(text: 'Plain public post', account_id: account.id, uri: be_present, replies_count: 0)
    expect(account.reload.statuses_count).to eq(1)
    expect(remaining).to eq('299')
    expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[status.id]])
  end

  context 'with a reply to a local public root' do
    let(:parent) { Fabricate(:status, visibility: :public) }

    it 'updates the author and first parent stat without changing the original conversation', :aggregate_failures do
      parent
      account
      expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', kind_of(Integer)).and_wrap_original do |enqueue, event, model, id|
        expect(Status.find(id)).to have_attributes(reply: true, in_reply_to_id: parent.id, uri: nil)
        expect(parent.reload.replies_count).to eq(0)
        expect(account.reload.statuses_count).to eq(0)
        enqueue.call(event, model, id)
      end
      previous_conversations = Conversation.count
      status = publish(text: 'First reply', thread: parent)

      expect(status.reload).to have_attributes(reply: true, thread: parent, conversation_id: parent.conversation_id,
                                               in_reply_to_account_id: parent.account_id, uri: be_present)
      expect(Conversation.count).to eq(previous_conversations)
      expect(parent.reload.status_stat).to have_attributes(replies_count: 1, favourites_count: 0, reblogs_count: 0, quotes_count: 0)
      expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[status.id]])
    end

    it 'increments the live parent tuple and leaves unrelated counters unchanged', :aggregate_failures do
      stat = StatusFixture.counts(StatusStat.new(status: parent), favourites_count: 7, reblogs_count: 4, quotes_count: 3, created_at: 1.day.ago, updated_at: 1.day.ago)
      StatusFixture.raw_counts(stat, replies_count: -5, untrusted_favourites_count: -3, untrusted_reblogs_count: StatusStat::MAX_UNTRUSTED_COUNT + 1)
      original_time = stat.reload.created_at
      allow(Posting::Queries::IncrementStatusStatCount).to receive(:call).and_wrap_original do |update, db, **binds|
        StatusFixture.raw_counts(stat, replies_count: 10, favourites_count: 8) if binds[:status_id] == parent.id
        update.call(db, **binds)
      end

      parent.preload_status_stat(stat)
      expect(StatusStat).not_to receive(:find_by).with(status_id: parent.id)

      publish(text: 'Reply uses live counters', thread: parent)

      expect(stat.reload).to have_attributes(created_at: original_time, updated_at: be > original_time, replies_count: 11,
                                             favourites_count: 8, reblogs_count: 4, quotes_count: 3,
                                             untrusted_favourites_count: -3, untrusted_reblogs_count: StatusStat::MAX_UNTRUSTED_COUNT + 1)
    end

    it 'does not replay when another writer creates the first parent stat', :aggregate_failures do
      parent
      account
      expect(Posting::Queries::InsertStatus).to receive(:call).once.and_call_original
      expect(Posting::Queries::IncrementStatusStatCount).to receive(:call).with(anything, status_id: parent.id, replies_delta: 1, reblogs_delta: 0).once.and_wrap_original do |update, db, **binds|
        on_separate_database_connection(ApplicationRecord) { StatusFixture.counts(StatusStat.new(status: Status.find(parent.id)), replies_count: 9) }
        update.call(db, **binds)
      end

      status = publish(text: 'Reply after first-stat contender', thread: parent)

      expect(status.reload).to have_attributes(in_reply_to_id: parent.id, uri: be_present)
      expect(account.reload.statuses_count).to eq(1)
      expect(parent.reload.replies_count).to eq(10)
      expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[status.id]])
    end
  end

  it 'rolls back post and conversation without charging or publishing if linking the root fails', :aggregate_failures do
    account
    expect(StatusGraphQueries::SetConversationRoot).to receive(:call).once.and_wrap_original do |link, db, **binds|
      link.call(db, **binds)
      db.pg.exec('SELECT 1 / 0').clear
    end

    expect do
      expect { publish }.to raise_error(PG::DivisionByZero, /division by zero/)
    end.to not_change(Status, :count).and not_change(Conversation, :count)

    expect(account.reload.statuses_count).to eq(0)
    expect(remaining).to eq('300')
    expect_no_publication
  end

  it 'does not dispatch on outer rollback and refunds rate and counters', :aggregate_failures do
    account
    expect do
      ApplicationRecord.transaction do
        status = publish(text: 'A rolled-back post #also_rolled_back')
        expect(Status.find(status.id)).to eq(status)
        status.text = 'Second save in the same transaction'
        Posting::Revision.commit!(status)
        expect(Status.find(status.id).text).to eq('Second save in the same transaction')
        expect(TriggerWebhookWorker).not_to have_enqueued_sidekiq_job('status.updated', 'Status', status.id)
        expect(account.reload.statuses_count).to eq(0)
        expect(remaining).to eq('299')
        expect_no_publication
        raise Mastodon::Persistence::Rollback
      end
    end.to not_change(Status, :count).and not_change(Conversation, :count)

    expect(account.reload.statuses_count).to eq(0)
    expect(remaining).to eq('300')
    expect_no_publication
  end

  context 'when a second write rolls back to its savepoint' do
    include_context 'with the standalone writer'

    def post_then_fail_edit
      status = Status.new(account:, text: 'Charged once')
      Posting::Insert.call(status, rate_limit: true)
      allow(Posting::Queries::ReviseContent).to receive(:call).and_raise(Mastodon::Persistence::RecordNotUnique)
      status.text = 'Rejected edit'
      expect { Posting::Revision.commit!(status) }.to raise_error(Mastodon::Persistence::RecordNotUnique)
      status.id
    end

    it 'keeps the charge for a committed post on the Rails writer' do
      account
      id = ApplicationRecord.transaction { post_then_fail_edit }

      expect(Status.find(id).text).to eq('Charged once')
      expect(remaining).to eq('299')
    end

    it 'keeps the charge for a committed post on the standalone writer' do
      account
      id = with_standalone_writer { |source| source.transaction { post_then_fail_edit } }

      expect(Status.find(id).text).to eq('Charged once')
      expect(remaining).to eq('299')
    end
  end

  it 'publishes the correct status for two calls on one service after outer commit', :aggregate_failures do
    account
    ids = ApplicationRecord.transaction do
      first = publish(text: 'First post after outer commit #one')
      second = publish(text: 'Second post after outer commit #two')
      expect_no_publication
      [first.id, second.id]
    end

    expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq(ids.map { |id| [id] })
    expect(DistributionWorker.jobs.pluck('args')).to eq(ids.map { |id| [id] })
    expect(Status.find(ids.first).tags.map(&:name)).to eq(['one'])
    expect(Status.find(ids.last).tags.map(&:name)).to eq(['two'])
    expect(account.reload.statuses_count).to eq(2)
  end

  it 'replays an existing posting result without loading uploads or publishing it twice', :aggregate_failures do
    status = publish(text: 'First request', idempotency: 'same-post')
    expect(Posting::Media).not_to receive(:load)
    expect(Posting::Publish).not_to receive(:call)

    replay = publish(text: 'Different text is not applied', idempotency: 'same-post')

    expect(replay).to have_attributes(id: status.id, text: 'First request')
    expect(redis.ttl("idempotency:status:#{account.id}:same-post")).to be_between(3590, 3600)
    expect(remaining).to eq('299')
    expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[status.id]])
  end

  it 'never replays or publishes when the status commit reply is lost', :aggregate_failures do
    account
    expect(Posting::Queries::InsertStatus).to receive(:call).once.and_wrap_original do |insert, db, **binds|
      insert.call(db, **binds).tap do
        connection = ApplicationRecord.connection_pool.active_connection
        allow(connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
          commit.call
          raise Mastodon::Persistence::ConnectionFailed, 'lost status COMMIT acknowledgement'
        end
      end
    end

    expect { publish(idempotency: 'ambiguous') }.to raise_error(Mastodon::Persistence::ConnectionFailed, 'lost status COMMIT acknowledgement')

    status = Status.account_feed_statuses(account.id, limit: 2).sole
    expect(status.uri).to be_nil
    expect(account.reload.statuses_count).to eq(0)
    expect(remaining).to eq('299')
    expect(redis.get("idempotency:status:#{account.id}:ambiguous")).to be_nil
    expect_no_publication
  end

  def publish(**options)
    service.call(account, { text: 'New public post', visibility: 'public', with_rate_limit: true }.merge(options))
  end

  def remaining
    RateLimiter.new(account, family: :statuses).to_headers.fetch('X-RateLimit-Remaining')
  end

  def expect_no_publication
    expect(TriggerWebhookWorker.jobs.pluck('args').select { |event,| event == 'status.created' }).to be_empty
    expect(LinkCrawlWorker.jobs).to be_empty
    expect(DistributionWorker.jobs).to be_empty
    expect(ActivityPub::DistributionWorker.jobs).to be_empty
  end
end
