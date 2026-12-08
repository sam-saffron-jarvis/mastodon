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
          label.start_with?('NativeConversationMuteQueries::') ||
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

  it 'does not probe without the environment flag' do
    events = probe_status_write(opt_in: nil) do
      post '/api/v1/statuses', headers: write_headers, params: { status: 'Stock' }
    end

    expect(response).to have_http_status(200)
    expect(events - interaction_reads(events)).to be_empty
  end

  it 'does not probe without the header' do
    events = probe_status_write { post '/api/v1/statuses', headers: headers, params: { status: 'Stock' } }

    expect(response).to have_http_status(200)
    expect(events - interaction_reads(events)).to be_empty
  end
end
