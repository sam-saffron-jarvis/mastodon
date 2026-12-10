# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Status lifecycle write spike', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication'

  let(:scopes) { 'write:statuses' }
  let(:write_headers) { headers.merge('X-Qsql-Write' => '1') }
  let(:original) { Fabricate(:status, account: Fabricate(:user).account, visibility: :public) }
  let(:owned_status) { Fabricate(:status, account: user.account) }

  def probe_status_write(opt_in: '1', &block)
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: opt_in) do
      capture_notifications(/\A(?:native\.write_spike|sql\.qsql)\z/, &block)
        .reject do |event|
          next false unless event.name == 'sql.qsql'

          label = event.payload[:label].to_s
          # Authentication and plain create callbacks are independent of the response experiment.
          label.start_with?('NativeConversationMuteQueries::', 'NativeStatusCreationQueries::', 'NativeApiAuthQueries::') ||
            %w(FilterCacheQueries::Rules NativeFeaturedTagQueries::IncrementTargets NativeFeaturedTagQueries::IncrementFor).include?(label)
        end
    end
  end

  # Stock status writes still use the serializer's independent typed
  # Bookmark and Favourite readers; none of these labels selects a native
  # status-lifecycle path or performs a write.
  def interaction_reads(events)
    labels = %w(BookmarkQueries::Exists BookmarkQueries::StatusIds FavouriteQueries::Exists FavouriteQueries::StatusIds)
    events.select { |event| event.name == 'sql.qsql' && labels.include?(event.payload[:label]) }
  end

  def expect_stock_write(events, endpoint, reason: :unsupported_shape)
    reads = interaction_reads(events)
    expect(reads.count { |event| event.payload[:label].start_with?('BookmarkQueries::') }).to be <= 2
    expect(reads.count { |event| event.payload[:label].start_with?('FavouriteQueries::') }).to be <= 2
    expected = { endpoint: endpoint, path: :stock, reason: }
    expect((events - reads).map { |event| [event.name, event.payload] }).to eq([['native.write_spike', expected]])
  end

  def expect_native_response(events, endpoint)
    expect(events.map(&:name)).to eq(%w(sql.qsql native.write_spike))
    expect(events.first.payload[:label]).to eq('NativeTimelineRelationshipQueries::StatusFlags')
    expect(events.last.payload).to eq(endpoint: endpoint, path: :native, reason: :supported)
  end

  it 'posts through the stock callbacks and distribution path with both opt-ins' do
    events = probe_status_write { post '/api/v1/statuses', headers: write_headers, params: { status: 'New status' } }

    expect(response).to have_http_status(200)
    status = user.account.statuses.sole
    expect(status).to have_attributes(text: 'New status', uri: be_present)
    expect(status.conversation.parent_status).to eq(status)
    expect(user.account.reload.statuses_count).to eq(1)
    expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.created', 'Status', status.id)
    expect(ActivityPub::DistributionWorker).to have_enqueued_sidekiq_job(status.id)
    expect_native_response(events, :status_create)
  end

  it 'returns a successful stock response when the post-commit native flag read fails' do
    allow(NativeTimelineRelationshipQueries::StatusFlags).to receive(:call) do |db, status_ids:, **|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
      expect(ActivityPub::DistributionWorker).to have_enqueued_sidekiq_job(status_ids.sole)
      db.pg.exec('EXECUTE qsql_spec_missing_status_flags')
    end

    events = probe_status_write { post '/api/v1/statuses', headers: write_headers, params: { status: 'New status' } }

    status = user.account.statuses.sole
    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(id: status.id.to_s, content: '<p>New status</p>', favourited: false, reblogged: false, bookmarked: false, muted: false, pinned: false)
    expect(user.account.reload.statuses_count).to eq(1)
    expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[status.id]])
    expect(NativeTimelineRelationshipQueries::StatusFlags).to have_received(:call).once
    expect_stock_write(events, :status_create, reason: :read_error)
  end

  it 'does not suppress programmer errors in the native flag read' do
    allow(NativeTimelineRelationshipQueries::StatusFlags).to receive(:call).and_raise(NoMethodError, 'unexpected bug')

    expect do
      probe_status_write { post '/api/v1/statuses', headers: write_headers, params: { status: 'New status' } }
    end.to raise_error(NoMethodError, 'unexpected bug')
  end

  it 'does not suppress native connection errors' do
    allow(NativeTimelineRelationshipQueries::StatusFlags).to receive(:call).and_raise(PG::ConnectionBad, 'connection lost')

    expect do
      probe_status_write { post '/api/v1/statuses', headers: write_headers, params: { status: 'New status' } }
    end.to raise_error(PG::ConnectionBad, 'connection lost')
  end

  it 'does not run a native relationship query for a tagged status' do
    events = probe_status_write do
      post '/api/v1/statuses', headers: write_headers, params: { status: 'New #tagged status' }
    end

    expect(response).to have_http_status(200)
    expect_stock_write(events, :status_create)
  end

  it 'inserts a plain post on the existing transaction and keeps the stock callbacks', :aggregate_failures do
    allow(NativeStatusCreationQueries::InsertPlainStatus).to receive(:call).and_wrap_original do |query, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      expect(Conversation.exists?(binds.fetch(:conversation_id))).to be(true)
      query.call(db, **binds)
    end

    events = capture_notifications('sql.qsql') do
      post '/api/v1/statuses', headers: headers, params: { status: '  Native plain insert  ' }
    end

    labels = events.map { |event| event.payload[:label] }.grep(/\ANativeStatusCreationQueries::/)
    expect(labels.take(2)).to eq(%w(NativeStatusCreationQueries::InsertRootConversation NativeStatusCreationQueries::InsertPlainStatus))
    expect(labels[2]).to match(/\ANativeStatusCreationQueries::LinkRootConversation(?:\[timestamp\])?\z/)

    status = user.account.statuses.sole
    expect(response).to have_http_status(:ok)
    expect(status).to have_attributes(text: 'Native plain insert', local: true, ordered_media_attachment_ids: [])
    expect(status.conversation).to have_attributes(parent_status: status, parent_account: status.account)
    expect(status.conversation.reload).to have_attributes(parent_status_id: status.id, parent_account_id: status.account_id)
    expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[status.id]])
    expect(NativeStatusCreationQueries::InsertPlainStatus).to have_received(:call).once
  end

  it 'stores a plain post URI on the writer after the creation transaction commits', :aggregate_failures do
    allow(NativeStatusCreationQueries::StoreLocalUri).to receive(:call).and_wrap_original do |query, db, id:, uri:|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
      expect(Status.find(id).uri).to be_nil
      query.call(db, id:, uri:)
    end

    post '/api/v1/statuses', headers: headers, params: { status: 'New plain status' }

    expect(response).to have_http_status(:ok)
    status = user.account.statuses.sole
    expect(status.uri).to eq(response.parsed_body[:uri])
    expect(NativeStatusCreationQueries::StoreLocalUri).to have_received(:call).once
    expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[status.id]])
  end

  it 'uses the plain URI callback for an eligible idempotent post' do
    allow(NativeStatusCreationQueries::StoreLocalUri).to receive(:call).and_call_original

    post '/api/v1/statuses', headers: headers.merge('Idempotency-Key' => 'plain-retry'), params: { status: 'New plain status', visibility: 'public' }

    expect(response).to have_http_status(:ok)
    expect(NativeStatusCreationQueries::StoreLocalUri).to have_received(:call).once
    expect(user.account.statuses.sole.uri).to eq(response.parsed_body[:uri])
  end

  it 'keeps the duplicate URI error after commit without retrying status creation', :aggregate_failures do
    allow(NativeStatusCreationQueries::StoreLocalUri).to receive(:call).and_raise(PG::UniqueViolation)

    expect do
      post '/api/v1/statuses', headers: headers, params: { status: 'New plain status' }
    end.to change { user.account.statuses.count }.by(1)

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to include(error: 'Duplicate record')
    expect(user.account.statuses.sole.uri).to be_nil
    expect(ActivityPub::DistributionWorker.jobs).to be_empty
  end

  it 'increments plain post counters after commit without changing last status ordering', :aggregate_failures do
    last_status_at = 2.days.from_now.change(usec: 0)
    user.account.account_stat.update!(statuses_count: 3, last_status_at:)
    allow(NativeStatusCreationQueries::IncrementAccountStatusCount).to receive(:call).and_wrap_original do |query, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
      query.call(db, **binds)
    end

    post '/api/v1/statuses', headers: headers, params: { status: 'Plain post for account counters' }

    expect(response).to have_http_status(:ok)
    expect(user.account.reload.account_stat).to have_attributes(statuses_count: 4, last_status_at:)
    expect(NativeStatusCreationQueries::IncrementAccountStatusCount).to have_received(:call).once
  end

  it 'advances the plain post counter to the exact status timestamp in another time zone' do
    user.account.account_stat.update!(last_status_at: 2.days.ago)
    Time.use_zone('Pacific/Auckland') do
      post '/api/v1/statuses', headers: headers, params: { status: 'Plain post with a newer timestamp' }
    end

    expect(response).to have_http_status(:ok)
    expect(user.account.reload.account_stat.last_status_at).to eq(user.account.statuses.sole.created_at)
  end

  it 'creates the account counter row for a plain post if it was absent' do
    AccountStat.where(account_id: user.account_id).delete_all

    post '/api/v1/statuses', headers: headers, params: { status: 'Plain post with no previous counters' }

    expect(response).to have_http_status(:ok)
    expect(AccountStat.find_by!(account_id: user.account_id)).to have_attributes(statuses_count: 1, last_status_at: user.account.statuses.sole.created_at)
  end

  it 'keeps stock account counter refresh when the caller already loaded the association' do
    account = user.account
    stats = account.account_stat
    stats.update!(statuses_count: 3)
    allow(NativeStatusCreationQueries::IncrementAccountStatusCount).to receive(:call).and_call_original

    PostStatusService.new.call(account, text: 'Plain post with loaded counters', native_plain_commit: true)

    expect(account.account_stat).to equal(stats)
    expect(stats.statuses_count).to eq(4)
    expect(NativeStatusCreationQueries::IncrementAccountStatusCount).not_to have_received(:call)
  end

  it 'keeps edit snapshots and broadcast on the stock path' do
    original_text = owned_status.text
    events = probe_status_write do
      put "/api/v1/statuses/#{owned_status.id}", headers: write_headers, params: { status: 'Revised status' }
    end

    expect(response).to have_http_status(200)
    expect(owned_status.reload.text).to eq('Revised status')
    expect(owned_status.edits.pluck(:text)).to contain_exactly(original_text, 'Revised status')
    expect(ActivityPub::StatusUpdateDistributionWorker).to have_enqueued_sidekiq_job(owned_status.id)
    expect_stock_write(events, :status_update)
  end

  it 'discards a status and queues stock redraft removal' do
    events = probe_status_write { delete "/api/v1/statuses/#{owned_status.id}", headers: write_headers }

    expect(response).to have_http_status(200)
    expect(Status.with_discarded.find(owned_status.id)).to be_discarded
    expect(RemovalWorker).to have_enqueued_sidekiq_job(owned_status.id, { 'redraft' => true })
    expect_stock_write(events, :status_delete)
  end

  it 'creates a boost through the stock callbacks and distribution path' do
    events = probe_status_write { post "/api/v1/statuses/#{original.id}/reblog", headers: write_headers }

    expect(response).to have_http_status(200)
    reblog = user.account.statuses.sole
    expect(reblog).to have_attributes(reblog_of_id: original.id, uri: be_present)
    expect(original.reload.reblogs_count).to eq(1)
    expect(response.parsed_body).to include(reblog: include(id: original.id.to_s, reblogs_count: 1))
    expect(ActivityPub::DistributionWorker).to have_enqueued_sidekiq_job(reblog.id)
    expect(LocalNotificationWorker).to have_enqueued_sidekiq_job(original.account_id, reblog.id, 'Status', 'reblog')
    expect_stock_write(events, :status_reblog)
  end

  it 'discards the boost and reports the stock predicted count' do
    reblog = ReblogService.new.call(user.account, original)
    events = probe_status_write { post "/api/v1/statuses/#{original.id}/unreblog", headers: write_headers }

    expect(response).to have_http_status(200)
    expect(Status.with_discarded.find(reblog.id)).to be_discarded
    expect(response.parsed_body).to include(id: original.id.to_s, reblogs_count: 0, reblogged: false)
    expect(RemovalWorker).to have_enqueued_sidekiq_job(reblog.id)
    expect_stock_write(events, :status_unreblog)
  end

  it 'reports stock when the target was never boosted' do
    events = probe_status_write { post "/api/v1/statuses/#{original.id}/unreblog", headers: write_headers }

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to include(id: original.id.to_s, reblogs_count: 0, reblogged: false)
    expect_stock_write(events, :status_unreblog)
  end

  it 'does not enter the reblog action for a hidden target' do
    private_status = Fabricate(:status, account: original.account, visibility: :private)
    events = probe_status_write { post "/api/v1/statuses/#{private_status.id}/reblog", headers: write_headers }

    expect(response).to have_http_status(404)
    expect(events).to be_empty
  end

  it 'checks for a poll at the original dispatch boundary for a plain post' do
    allow(NativeStatusCreationQueries::PollPresent).to receive(:call).and_wrap_original do |query, db, status_id:|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
      expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[status_id]])
      query.call(db, status_id:)
    end

    post '/api/v1/statuses', headers: headers, params: { status: 'No attached poll' }

    expect(response).to have_http_status(:ok)
    expect(NativeStatusCreationQueries::PollPresent).to have_received(:call).once
    expect(PollExpirationNotifyWorker.jobs).to be_empty
  end

  it 'dispatches a poll attached after committing the plain status' do
    allow(ActivityPub::DistributionWorker).to receive(:perform_async).and_wrap_original do |enqueue, status_id|
      Poll.create!(status_id: status_id, account: user.account, options: %w(Yes No), expires_at: 1.hour.from_now)
      enqueue.call(status_id)
    end

    post '/api/v1/statuses', headers: headers, params: { status: 'Late poll' }

    poll = Poll.find_by!(status_id: user.account.statuses.sole.id)
    expect(response).to have_http_status(:ok)
    expect(PollExpirationNotifyWorker.jobs.pluck('args')).to eq([[poll.id]])
  end

  it 'reads a plain response snapshot after commit on the writer', :aggregate_failures do
    allow(NativeStatusCreationQueries::ResponseSnapshot).to receive(:call).and_wrap_original do |query, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
      query.call(db, **binds).tap { |row| expect(row.account_stat.fetch('statuses_count')).to eq(1) }
    end

    events = capture_notifications('sql.active_record') do
      post '/api/v1/statuses', headers: headers, params: { status: 'Read committed counters' }
    end

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(replies_count: 0, reblogs_count: 0, favourites_count: 0, quotes_count: 0)
    expect(response.parsed_body[:account]).to include(statuses_count: 1)
    expect(response.parsed_body).to include(mentions: [], card: nil)
    reads = events.filter_map { |event| event.payload[:sql] if event.payload[:name] != 'SCHEMA' }
    expect(reads).not_to include(a_string_matching(/\ASELECT.*\bFROM "?(account_stats|status_stats|mentions|tagged_objects|preview_cards_statuses)"?/m))
    expect(NativeStatusCreationQueries::ResponseSnapshot).to have_received(:call).once
  end

  it 'still renders an active mention written after the status committed' do
    author = Fabricate(:user).account
    allow(LinkCrawlWorker).to receive(:perform_async).and_wrap_original do |enqueue, id|
      Mention.create!(status_id: id, account: author)
      enqueue.call(id)
    end

    post '/api/v1/statuses', headers: headers, params: { status: 'Created before the mention' }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:mentions].pluck(:id)).to eq([author.id.to_s])
  end

  it 'keeps the committed response when the optional snapshot read fails' do
    allow(NativeStatusCreationQueries::ResponseSnapshot).to receive(:call) do |db, **|
      db.pg.exec('EXECUTE qsql_spec_missing_response_stats')
    end

    post '/api/v1/statuses', headers: headers, params: { status: 'Read counters through stock fallback' }

    status = user.account.statuses.sole
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:account]).to include(statuses_count: 1)
    expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[status.id]])
    expect(NativeStatusCreationQueries::ResponseSnapshot).to have_received(:call).once
  end

  it 'batches plain create response flags without entering the opt-in experiment' do
    events = probe_status_write(opt_in: nil) do
      post '/api/v1/statuses', headers: headers, params: { status: 'Default path' }
    end

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(favourited: false, reblogged: false, bookmarked: false, muted: false, pinned: false)
    expect(events.map { |event| [event.name, event.payload[:label]] }).to eq([['sql.qsql', 'NativeTimelineRelationshipQueries::StatusFlags']])
  end

  context 'with the standalone reply writer available' do
    before do
      allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    end

    def post_reply(id, text: 'A plain reply')
      request_headers = headers
      ApplicationRecord.connection_pool.release_connection
      post '/api/v1/statuses', headers: request_headers, params: { status: text, visibility: 'public', in_reply_to_id: id.to_s }, as: :json
    end

    it 'looks up the visible parent directly and renders stock JSON with the actual conversation mute', :aggregate_failures do
      user.account.mute_conversation!(original.conversation)
      allow(NativeStatusContextQueries::RootStatus).to receive(:call).and_wrap_original do |query, db, **binds|
        expect(Status.connection_pool.active_connection?).to be_falsey
        query.call(db, **binds)
      end
      allow(NativeStatusCreationQueries::ResponseConversationId).to receive(:call).and_call_original

      post_reply(original.id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(content: '<p>A plain reply</p>', in_reply_to_id: original.id.to_s,
                                              in_reply_to_account_id: original.account_id.to_s, muted: true,
                                              mentions: [], tags: [], media_attachments: [], poll: nil, card: nil, quote: nil)
      expect(NativeStatusContextQueries::RootStatus).to have_received(:call).once
      expect(NativeStatusCreationQueries::ResponseConversationId).to have_received(:call).with(anything, id: original.conversation_id).once
    end

    it 'falls back to the stock parent read after a translated cancellation', :aggregate_failures do
      expect(NativeStatusContextQueries::RootStatus).to receive(:call).once do
        raise ActiveRecord::QueryCanceled, cause: PG::QueryCanceled.new
      end
      allow(Status).to receive(:find).and_call_original

      post_reply(original.id)

      expect(Status).to have_received(:find).with(original.id.to_s)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(in_reply_to_id: original.id.to_s)
    end

    it 'does not use a dangling conversation ID for response flags', :aggregate_failures do
      id = original.conversation_id
      Conversation.delete(id)
      allow(NativeTimelineRelationshipQueries::StatusFlags).to receive(:call).and_call_original

      post_reply(original.id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(muted: false)
      expect(user.account.statuses.sole.conversation_id).to eq(id)
      expect(NativeTimelineRelationshipQueries::StatusFlags).to have_received(:call).with(anything, hash_including(conversation_ids: [nil])).once
    end

    it 'keeps a forbidden parent indistinguishable from a missing parent', :aggregate_failures do
      original.account.block!(user.account)
      allow(HomeTimelineDatabase).to receive(:with_status_creation_writer).and_call_original

      post_reply(original.id)
      hidden = [response.status, response.parsed_body]
      post_reply((2**63) - 1)

      expect(hidden).to eq([404, response.parsed_body])
      expect(response).to have_http_status(:not_found)
      expect(user.account.statuses).to be_empty
      expect(HomeTimelineDatabase).not_to have_received(:with_status_creation_writer)
    end

    it 'keeps rich replies and noncanonical IDs on the stock writer', :aggregate_failures do
      allow(HomeTimelineDatabase).to receive(:with_status_creation_writer).and_call_original

      post_reply(original.id, text: 'A #tagged reply')
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body[:tags].pluck(:name)).to eq(['tagged'])
      post_reply("0#{original.id}")
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body[:in_reply_to_id]).to eq(original.id.to_s)
      expect(HomeTimelineDatabase).not_to have_received(:with_status_creation_writer)
    end
  end

  it 'does not enter the write experiment without the environment flag' do
    events = probe_status_write(opt_in: nil) do
      post '/api/v1/statuses', headers: write_headers, params: { status: 'Stock' }
    end

    expect(response).to have_http_status(200)
    expect(events.map(&:name)).not_to include('native.write_spike')
  end

  it 'does not enter the write experiment without the header' do
    events = probe_status_write { post '/api/v1/statuses', headers: headers, params: { status: 'Default path' } }

    expect(response).to have_http_status(200)
    expect(events.map(&:name)).not_to include('native.write_spike')
  end
end
