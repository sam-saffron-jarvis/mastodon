# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Status lifecycle API', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:statuses'

  let(:actor) { user.account }
  let(:original) { Fabricate(:status, visibility: :public) }
  let(:owned_status) { Fabricate(:status, account: actor, text: 'Original status') }

  describe 'creating a status' do
    it 'commits the normalized status, URI, conversation and count before distributing it', :aggregate_failures do
      actor_id = actor.id
      expect(ActivityPub::DistributionWorker).to receive(:perform_async).once.and_wrap_original do |enqueue, status_id|
        on_separate_database_connection(ApplicationRecord) do
          saved = Status.find(status_id)
          expect(saved).to have_attributes(text: 'New status', local: true, ordered_media_attachment_ids: [], uri: be_present)
          expect(saved.conversation).to have_attributes(parent_status_id: saved.id, parent_account_id: actor_id)
          expect(Account.find(actor_id).statuses_count).to eq(1)
        end
        enqueue.call(status_id)
      end

      create_status(status: '  New status  ')

      expect(response).to have_http_status(:ok)
      status = Status.account_feed_statuses(actor.id, limit: 2).sole
      expect(response.parsed_body).to include(id: status.id.to_s, uri: status.uri, content: '<p>New status</p>',
                                              favourited: false, reblogged: false, bookmarked: false, muted: false, pinned: false,
                                              replies_count: 0, reblogs_count: 0, favourites_count: 0, quotes_count: 0,
                                              mentions: [], card: nil, account: include(statuses_count: 1))
      expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.created', 'Status', status.id).once
      expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[status.id]])
      expect(PollExpirationNotifyWorker.jobs).to be_empty
    end

    it 'returns an idempotent status with its original URI and no duplicate publication', :aggregate_failures do
      request_headers = headers.merge('Idempotency-Key' => 'posted-status')
      create_status(request_headers:, status: 'First text')
      original_response = response.parsed_body

      create_status(request_headers:, status: 'Replacement text')

      expect(response).to have_http_status(:ok)
      status = Status.account_feed_statuses(actor.id, limit: 2).sole
      expect(response.parsed_body).to eq(original_response)
      expect(status).to have_attributes(text: 'First text', uri: original_response.fetch(:uri))
      expect(status.uri).to be_present
      expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[status.id]])
    end

    it 'keeps a committed post but never retries or distributes if its later URI write violates uniqueness', :aggregate_failures do
      conflict = original.uri
      headers
      expect(Posting::Queries::StoreUri).to receive(:call).once.and_wrap_original do |update, db, id:, **|
        expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
        update.call(db, id:, uri: conflict)
      end

      expect { create_status(status: 'New status with a colliding URI') }
        .to change(Status, :count).by(1).and change(Conversation, :count).by(1)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to include(error: 'Duplicate record')
      status = Status.account_feed_statuses(actor.id, limit: 2).sole
      expect(status.uri).to be_nil
      expect(status.conversation.parent_status_id).to eq(status.id)
      expect(actor.reload.statuses_count).to eq(1)
      expect(status_rate_remaining).to eq('299')
      expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.created', 'Status', status.id).once
      expect(ActivityPub::DistributionWorker.jobs).to be_empty
      expect(DistributionWorker.jobs).to be_empty
    end

    it 'does not publish when a deferred database constraint rejects the creation commit', :aggregate_failures do
      headers
      expect(Posting::Queries::InsertStatus).to receive(:call).once.and_wrap_original do |insert, db, **binds|
        insert.call(db, **binds).tap do
          db.pg.exec('CREATE TEMP TABLE status_lifecycle_commit_check (n integer UNIQUE DEFERRABLE INITIALLY DEFERRED) ON COMMIT DROP').clear
          db.pg.exec('INSERT INTO status_lifecycle_commit_check (n) VALUES (1), (1)').clear
        end
      end

      expect { create_status(status: 'A post rejected at commit') }
        .to not_change(Status, :count).and not_change(Conversation, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to include(error: 'Duplicate record')
      expect(actor.reload.statuses_count).to eq(0)
      expect(status_rate_remaining).to eq('300')
      expect_no_create_jobs
    end

    it 'increments the count without moving a later last-post timestamp backward', :aggregate_failures do
      last_status_at = 2.days.from_now.change(usec: 0)
      actor.account_stat.update!(statuses_count: 3, last_status_at:)

      create_status(status: 'Plain post for account counters')

      expect(response).to have_http_status(:ok)
      expect(actor.reload.account_stat).to have_attributes(statuses_count: 4, last_status_at:)
      expect(response.parsed_body[:account]).to include(statuses_count: 4)
    end

    it 'advances last-post time to the exact persisted instant in another time zone', :aggregate_failures do
      actor.account_stat.update!(last_status_at: 2.days.ago)
      Time.use_zone('Pacific/Auckland') { create_status(status: 'A newer post') }

      expect(response).to have_http_status(:ok)
      expect(actor.reload.account_stat.last_status_at).to eq(Status.account_feed_statuses(actor.id, limit: 2).sole.created_at)
    end

    it 'creates the missing counter row with the exact persisted status timestamp', :aggregate_failures do
      AccountStat.for_account(actor.id)&.destroy!

      create_status(status: 'A post with no previous counters')

      expect(response).to have_http_status(:ok)
      expect(AccountStat.for_account(actor.id)).to have_attributes(statuses_count: 1, last_status_at: Status.account_feed_statuses(actor.id, limit: 2).sole.created_at)
    end

    it 'refreshes an already loaded account counter after the post commits', :aggregate_failures do
      stats = actor.account_stat
      stats.update!(statuses_count: 3)

      PostStatusService.new.call(actor, text: 'Post with loaded counters')

      expect(actor.account_stat).to have_attributes(id: stats.id, statuses_count: 4)
      expect(AccountStat.find(stats.id).statuses_count).to eq(4)
    end

    it 'renders tags and an active mention committed after creation', :aggregate_failures do
      mention_account = Fabricate(:account)
      expect(LinkCrawlWorker).to receive(:perform_async).once.and_wrap_original do |enqueue, id|
        on_separate_database_connection(ApplicationRecord) do
          Mention.new(status_id: id, account: Account.find(mention_account.id)).save!
        end
        enqueue.call(id)
      end

      create_status(status: 'New #tagged status')

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(tags: [include(name: 'tagged')], mentions: [include(id: mention_account.id.to_s)])
      expect(Status.account_feed_statuses(actor.id, limit: 2).sole.tags.map(&:name)).to eq(['tagged'])
    end

    it 'schedules expiry for a poll attached by a committed distribution hook', :aggregate_failures do
      actor_id = actor.id
      expect(ActivityPub::DistributionWorker).to receive(:perform_async).once.and_wrap_original do |enqueue, id|
        on_separate_database_connection(ApplicationRecord) do
          Poll.new(status_id: id, account: Account.find(actor_id), options: %w(Yes No), expires_at: 1.hour.from_now).save!
        end
        enqueue.call(id)
      end

      create_status(status: 'Post with a late poll')

      expect(response).to have_http_status(:ok)
      poll = Poll.find_by!(status_id: Status.account_feed_statuses(actor.id, limit: 2).sole.id)
      expect(PollExpirationNotifyWorker.jobs.pluck('args')).to eq([[poll.id]])
    end

    it 'surfaces an unexpected response read failure without undoing or replaying the committed post', :aggregate_failures do
      request_headers = headers.merge('Idempotency-Key' => 'render-error')
      failed = false
      allow(Favourites::Queries::Exists).to receive(:call).and_wrap_original do |read, db, **binds|
        unless failed
          failed = true
          raise PG::ConnectionBad, 'response connection lost'
        end
        read.call(db, **binds)
      end

      expect { create_status(request_headers:, status: 'Committed before rendering') }.to raise_error(PG::ConnectionBad, 'response connection lost')
      status = Status.account_feed_statuses(actor.id, limit: 2).sole
      expect(status.uri).to be_present
      expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[status.id]])

      create_status(request_headers:, status: 'Do not replay')

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(id: status.id.to_s)
      expect(actor.reload.statuses_count).to eq(1)
      expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[status.id]])
    end
  end

  describe 'editing and deleting a status' do
    it 'returns the revised text and broadcasts only after the edit history commits', :aggregate_failures do
      status_id = owned_status.id
      expect(ActivityPub::StatusUpdateDistributionWorker).to receive(:perform_async).with(status_id).once.and_wrap_original do |enqueue, id|
        on_separate_database_connection(ApplicationRecord) do
          expect(Status.find(id).edits.pluck(:text)).to contain_exactly('Original status', 'Revised status')
        end
        enqueue.call(id)
      end

      put "/api/v1/statuses/#{status_id}", headers: headers, params: { status: 'Revised status' }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(content: '<p>Revised status</p>')
      expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.updated', 'Status', status_id).twice
      expect(owned_status.reload).to have_attributes(text: 'Revised status', edited_at: be_present)
    end

    it 'restores the content and history when the caller rolls back the edit', :aggregate_failures do
      status_id = owned_status.id
      headers
      ApplicationRecord.transaction do
        put "/api/v1/statuses/#{status_id}", headers: headers, params: { status: 'Rolled back edit' }

        expect(response).to have_http_status(:ok)
        expect(Status.find(status_id).edits.pluck(:text)).to contain_exactly('Original status', 'Rolled back edit')
        expect(ActivityPub::StatusUpdateDistributionWorker.jobs).to be_empty
        raise Mastodon::Persistence::Rollback
      end

      expect(owned_status.reload).to have_attributes(text: 'Original status', edited_at: nil)
      expect(owned_status.edits).to be_empty
      expect(ActivityPub::StatusUpdateDistributionWorker.jobs).to be_empty
    end

    it 'returns the status for redrafting and queues one removal for the discarded row', :aggregate_failures do
      status_id = owned_status.id

      delete "/api/v1/statuses/#{status_id}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(id: status_id.to_s, text: 'Original status')
      expect(Status.find_including_discarded!(status_id)).to be_discarded
      expect(StatusStat.for_status(status_id)).to have_attributes(reblogs_count: 0, replies_count: 0)
      expect(RemovalWorker).to have_enqueued_sidekiq_job(status_id, { 'redraft' => true }).once
    end
  end

  describe 'boosting and undoing a boost' do
    it 'publishes a boost once with the updated original counter', :aggregate_failures do
      post "/api/v1/statuses/#{original.id}/reblog", headers: headers

      expect(response).to have_http_status(:ok)
      boost = Status.account_feed_statuses(actor.id, limit: 2).sole
      expect(boost).to have_attributes(reblog_of_id: original.id, uri: be_present)
      expect(original.reload.reblogs_count).to eq(1)
      expect(response.parsed_body).to include(reblog: include(id: original.id.to_s, reblogs_count: 1))
      expect(ActivityPub::DistributionWorker).to have_enqueued_sidekiq_job(boost.id).once
      expect(LocalNotificationWorker).to have_enqueued_sidekiq_job(original.account_id, boost.id, 'Status', 'reblog').once
    end

    it 'discards an owned boost and returns the predicted counter without scheduling twice', :aggregate_failures do
      boost = ReblogService.new.call(actor, original)
      url = "/api/v1/statuses/#{original.id}/unreblog"

      post url, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(id: original.id.to_s, reblogs_count: 0, reblogged: false)
      expect(Status.find_including_discarded!(boost.id)).to be_discarded

      # With no kept boost the second request returns the currently persisted
      # count; only the removal worker owns the eventual decrement.
      post url, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(reblogs_count: 1, reblogged: false)
      expect(RemovalWorker).to have_enqueued_sidekiq_job(boost.id).once

      RemovalWorker.drain
      expect(original.reload.reblogs_count).to eq(0)
      expect(Status.find_by(id: boost.id)).to be_nil
    end

    it 'denies boosting a hidden target and never queues publication or removal', :aggregate_failures do
      StatusFixture.write_row(original, visibility: :private)

      post "/api/v1/statuses/#{original.id}/reblog", headers: headers

      expect(response).to have_http_status(:not_found)
      expect(Status.kept_count_for_account(actor.id)).to eq(0)
      expect_no_create_jobs(except: [original.id])
      expect(RemovalWorker.jobs).to be_empty
    end
  end

  describe 'replying to a status' do
    it 'uses the actual parent conversation and its mute flag', :aggregate_failures do
      actor.mute_conversation!(original.conversation)

      reply_to(original.id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(content: '<p>A reply</p>', in_reply_to_id: original.id.to_s,
                                              in_reply_to_account_id: original.account_id.to_s, muted: true,
                                              mentions: [], tags: [], media_attachments: [], poll: nil, card: nil, quote: nil)
      expect(Status.account_feed_statuses(actor.id, limit: 2).sole.conversation_id).to eq(original.conversation_id)
    end

    it 'recovers a cancelled typed parent read through the same visibility policy', :aggregate_failures do
      original.account.block!(actor)
      expect(NativeStatusContextQueries::RootStatus).to receive(:call).once do
        raise Mastodon::Persistence::QueryCanceled, cause: PG::QueryCanceled.new
      end

      reply_to(original.id)

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to include(error: I18n.t('statuses.errors.in_reply_not_found'))
      expect(Status.kept_count_for_account(actor.id)).to eq(0)
      expect_no_create_jobs(except: [original.id])
    end

    it 'continues once for a visible parent after a recoverable read failure', :aggregate_failures do
      parent_id = original.id
      expect(NativeStatusContextQueries::RootStatus).to receive(:call).once do
        raise Mastodon::Persistence::QueryCanceled, cause: PG::QueryCanceled.new
      end

      reply_to(parent_id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(in_reply_to_id: parent_id.to_s)
      reply = Status.account_feed_statuses(actor.id, limit: 2).sole
      expect(reply.conversation_id).to eq(original.conversation_id)
      expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[reply.id]])
    end

    it 'does not report a conversation mute for a missing parent conversation', :aggregate_failures do
      original_id = original.id
      conversation_id = original.conversation_id
      actor.mute_conversation!(original.conversation)
      Status.write { |db| StatusFixture::DeleteConversation.call(db, id: conversation_id) }

      reply_to(original_id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(muted: false)
      expect(Status.account_feed_statuses(actor.id, limit: 2).sole.conversation_id).to eq(conversation_id)
    end

    it 'keeps a forbidden parent indistinguishable from a missing parent', :aggregate_failures do
      original.account.block!(actor)
      reply_to(original.id)
      hidden = [response.status, response.parsed_body]

      reply_to((2**63) - 1)

      expect(hidden).to eq([404, response.parsed_body])
      expect(response).to have_http_status(:not_found)
      expect(Status.kept_count_for_account(actor.id)).to eq(0)
    end

    it 'accepts rich replies and compatible noncanonical IDs', :aggregate_failures do
      reply_to(original.id, text: 'A #tagged reply')
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body[:tags].pluck(:name)).to eq(['tagged'])

      reply_to("0#{original.id}")

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(in_reply_to_id: original.id.to_s)
    end
  end

  def create_status(request_headers: headers, **params)
    post '/api/v1/statuses', headers: request_headers, params: params
  end

  def reply_to(id, text: 'A reply')
    create_status(status: text, visibility: 'public', in_reply_to_id: id.to_s)
  end

  def status_rate_remaining
    RateLimiter.new(actor, family: :statuses).to_headers.fetch('X-RateLimit-Remaining')
  end

  def expect_no_create_jobs(except: [])
    creations = TriggerWebhookWorker.jobs.pluck('args').filter_map { |event, _, id| id if event == 'status.created' }
    expect(creations - except).to be_empty
    expect(ActivityPub::DistributionWorker.jobs).to be_empty
    expect(DistributionWorker.jobs).to be_empty
  end
end
