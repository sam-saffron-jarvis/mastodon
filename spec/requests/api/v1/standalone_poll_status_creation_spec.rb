# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Standalone poll status creation', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication'

  let(:scopes) { 'write:statuses' }
  let(:poll_options) { ['Yes, please', 'No "thanks" \\ maybe'] }
  let(:params) do
    { status: '  Which option would you choose?  ', visibility: 'public',
      poll: { options: [" #{poll_options.first} ", ' ', " #{poll_options.last}\t"], expires_in: '3600', multiple: 'true', hide_totals: 'true' } }
  end

  around do |example|
    pools = HomeTimelineDatabase.instance_variable_get(:@pools)
    writer_config = HomeTimelineDatabase.instance_variable_get(:@writer_config)
    config = ApplicationRecord.connection_pool.db_config
    pool = HomeTimelineDatabase.send(:build_pool, config, Rails.application.config.qsql)
    HomeTimelineDatabase.instance_variable_set(:@writer_config, config)
    HomeTimelineDatabase.instance_variable_set(:@pools, { writing: pool, reading: pool }.freeze)
    example.run
  ensure
    HomeTimelineDatabase.instance_variable_set(:@pools, pools)
    HomeTimelineDatabase.instance_variable_set(:@writer_config, writer_config)
    pool&.disconnect!
  end

  before do
    headers
    ApplicationRecord.connection_pool.release_connection
  end

  it 'commits the normalized nested poll in Rails row order without a draft checkout and renders it with the stock serializer', :aggregate_failures do
    # Production preloads this model metadata before the first request.
    Poll.primary_key
    Status.primary_key
    pool = ApplicationRecord.connection_pool
    pool.release_connection
    draft_checkouts = []
    allow(pool).to receive(:checkout).and_wrap_original do |checkout, *args|
      frame = caller_locations.find { |location| location.base_label == 'build_draft' && location.path.end_with?('post_status_service/standalone_plain_creation.rb') }
      draft_checkouts << frame if frame
      checkout.call(*args)
    end

    allow(NativeStatusCreationQueries::InsertStandalonePoll).to receive(:call).and_wrap_original do |insert, db, status_id:, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      db.pg.exec_params('SELECT poll_id FROM statuses WHERE id = $1', [status_id]) do |result|
        expect(result.values).to eq([[nil]])
      end
      insert.call(db, status_id:, **binds)
    end
    allow(PollExpirationNotifyWorker).to receive(:perform_at).and_wrap_original do |enqueue, expires_at, poll_id|
      expect(ActivityPub::DistributionWorker.jobs.size).to eq(1)
      enqueue.call(expires_at, poll_id)
    end

    travel_to(Time.current.change(nsec: 123_456_789), with_usec: true) do
      expires_at = 1.hour.from_now
      events = capture_notifications('sql.qsql') do
        post '/api/v1/statuses', headers: headers, params: params, as: :json
      end

      expect(response).to have_http_status(:ok)
      expect(draft_checkouts).to be_empty
      labels = events.filter_map { |event| event.payload[:label] }.grep(/\ANativeStatusCreationQueries::/)
      expect(labels.take(7)).to eq(%w(NativeStatusCreationQueries::InsertRootConversation
                                      NativeStatusCreationQueries::InsertStandalonePlainStatus
                                      NativeStatusCreationQueries::InsertStandalonePoll
                                      NativeStatusCreationQueries::LinkStandalonePoll
                                      NativeStatusCreationQueries::LinkRootConversation[timestamp]
                                      NativeStatusCreationQueries::IncrementAccountStatusCount
                                      NativeStatusCreationQueries::StoreLocalUri))
      status = user.account.statuses.sole
      poll = status.poll
      expect(status).to have_attributes(text: 'Which option would you choose?', poll_id: poll.id, uri: be_present, updated_at: status.created_at)
      expect(status.conversation.parent_status_id).to eq(status.id)
      expect(poll).to have_attributes(status_id: status.id, account_id: status.account_id, options: poll_options, cached_tallies: [0, 0],
                                     voters_count: 0, votes_count: 0, expires_at: expires_at.getutc.floor(6), multiple: true, hide_totals: true)
      expect(response.parsed_body[:poll]).to include(id: poll.id.to_s, expires_at: poll.expires_at.as_json, expired: false, multiple: true,
                                                   votes_count: 0, voters_count: 0, voted: true, own_votes: [],
                                                   options: poll_options.map { |title| { title: title, votes_count: nil } })
      expect(TriggerWebhookWorker.jobs.pluck('args').select { |event, *| event == 'status.created' }).to eq([['status.created', 'Status', status.id]])
      expect(PollExpirationNotifyWorker).to have_received(:perform_at).with(expires_at, poll.id).once
    end
  end

  it 'returns the stock successful response when antispam silently drops a poll', :aggregate_failures do
    expect(Antispam).to receive(:new).twice.and_wrap_original do |build, draft|
      build.call(draft).tap do |antispam|
        allow(antispam).to receive(:local_preflight_check!) { raise Antispam::SilentlyDrop, draft }
      end
    end
    expect(HomeTimelineDatabase).not_to receive(:with_status_creation_writer)

    freeze_time do
      # Both stock and direct paths generate a random throwaway ID for the
      # discarded draft. Pin just that source to compare the complete JSON.
      allow(Mastodon::Snowflake).to receive(:id_at).and_wrap_original do |id_at, timestamp, **options|
        id_at.call(timestamp, **options, with_random: false)
      end
      post '/api/v1/statuses', headers: headers.merge('Idempotency-Key' => 'stock-silent-poll'), params: params, as: :json
      expect(response).to have_http_status(:ok)
      stock_body = response.body
      ApplicationRecord.connection_pool.release_connection

      expect(PostStatusService::StandalonePlainCreation).to receive(:new).once.and_call_original
      post '/api/v1/statuses', headers: headers, params: params, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.body).to eq(stock_body)
    end

    expect(user.account.statuses).to be_empty
    expect(Poll.where(account_id: user.account.id)).to be_empty
    expect(PollExpirationNotifyWorker.jobs).to be_empty
    expect(TriggerWebhookWorker.jobs.pluck('args').map(&:first)).not_to include('status.created')
  end

  it 'renders poll filters, cache hits and misses, and own votes without Rails SQL', :aggregate_failures do
    cached_emoji = Fabricate(:custom_emoji, shortcode: 'cached_poll')
    Fabricate(:custom_emoji, shortcode: 'uncached_poll')
    cached_emoji.update_columns(disabled: true)
    cache_key = EntityCache.instance.to_key(:emoji, cached_emoji.shortcode, nil)
    Rails.cache.write(cache_key, cached_emoji)
    FilterRepository.new(user.account).create!(Filters::Category.new(phrase: 'Poll option match', context: %w(home), action: :warn, keywords_attributes: [{ keyword: 'choose blue' }]))
    ApplicationRecord.connection_pool.release_connection

    options = ['choose blue :cached_poll:', 'choose red :uncached_poll:']
    events = capture_notifications('sql.active_record') do
      post '/api/v1/statuses', headers: headers, params: params.deep_merge(poll: { options: }), as: :json
    end

    expect(response).to have_http_status(:ok)
    expect(events.reject { |event| event.payload[:name] == 'SCHEMA' }).to be_empty
    expect(ApplicationRecord.connection_pool.active_connection?).to be_falsey
    expect(response.parsed_body[:filtered]).to contain_exactly(hash_including(keyword_matches: ['choose blue']))
    expect(response.parsed_body[:poll]).to include(own_votes: [])
    expect(response.parsed_body[:poll][:emojis].pluck(:shortcode)).to eq(%w(cached_poll uncached_poll))
    expect(response.parsed_body[:emojis].pluck(:shortcode)).to eq(%w(cached_poll uncached_poll))
    expect(Rails.cache.read(EntityCache.instance.to_key(:emoji, 'uncached_poll', nil))).to be_a(CustomEmoji)
  ensure
    Rails.cache.delete(cache_key) if cache_key
    Rails.cache.delete(EntityCache.instance.to_key(:emoji, 'uncached_poll', nil))
  end

  it 'uses the dispatch poll for expiry, reads a fresh poll for rendering, and observes later votes' do
    render_expiration = 2.hours.from_now.change(usec: 234_567)
    allow(PollExpirationNotifyWorker).to receive(:perform_at).and_wrap_original do |enqueue, expiry, poll_id|
      expect(expiry).to be < render_expiration
      enqueue.call(expiry, poll_id)
      Poll.find(poll_id).update_columns(expires_at: render_expiration, options: %w(Updated Unchanged))
    end
    expect(NativeStatusCreationQueries::RenderPoll).to receive(:call).once.and_wrap_original do |read, db, poll_id:|
      read.call(db, poll_id:).tap do |row|
        ApplicationRecord.with_connection(prevent_permanent_checkout: true) do
          PollVoteRepository.run(PollVoteQueries::Insert, poll_id:, account_id: row.account_id, choice: 1, uri: nil, now: PollVoteRepository.timestamp)
        end
      end
    end

    post '/api/v1/statuses', headers: headers, params: params, as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:poll]).to include(expires_at: render_expiration.as_json, own_votes: [1])
    expect(response.parsed_body[:poll][:options].pluck(:title)).to eq(%w(Updated Unchanged))
  end

  it 'looks for a late quote after the poll expiry enqueue' do
    remote = Fabricate(:account, domain: 'remote.example')
    target = Fabricate(:status, account: remote)
    ApplicationRecord.connection_pool.release_connection
    quote = nil
    allow(PollExpirationNotifyWorker).to receive(:perform_at).and_wrap_original do |enqueue, expiry, poll_id|
      enqueue.call(expiry, poll_id)
      quote = Quote.create!(status: Poll.find(poll_id).status, quoted_status: target)
    end

    post '/api/v1/statuses', headers: headers, params: params, as: :json

    expect(response).to have_http_status(:ok)
    expect(ActivityPub::QuoteRequestWorker).to have_enqueued_sidekiq_job(quote.id)
  end

  it 'returns the same nested poll validation errors as stock without opening the writer' do
    invalid = params.merge(poll: { options: [' Same ', 'Same'], expires_in: 60 })
    expect(HomeTimelineDatabase).not_to receive(:with_status_creation_writer)

    post '/api/v1/statuses', headers: headers.merge('Idempotency-Key' => 'invalid-stock-poll'), params: invalid, as: :json
    expect(response).to have_http_status(:unprocessable_content)
    stock_body = response.parsed_body
    expect(stock_body.fetch(:error)).to include(I18n.t('polls.errors.duplicate_options'), I18n.t('polls.errors.duration_too_short'))
    ApplicationRecord.connection_pool.release_connection

    expect(PostStatusService::StandalonePlainCreation).to receive(:new).once.and_call_original
    post '/api/v1/statuses', headers: headers, params: invalid, as: :json

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to eq(stock_body)
    expect(Status.where(account_id: user.account_id)).not_to exist
    expect(Poll.where(account_id: user.account_id)).not_to exist
    expect(PollExpirationNotifyWorker.jobs).to be_empty
  end

  it 'keeps an explicit null poll flag and its database error on the stock path' do
    expect(HomeTimelineDatabase).not_to receive(:with_status_creation_writer)

    expect do
      post '/api/v1/statuses', headers: headers, params: params.deep_merge(poll: { multiple: nil }), as: :json
    end.to raise_error(ActiveRecord::NotNullViolation, /multiple/)
  end

  it 'keeps a public poll reply in the parent conversation and commits the poll before publishing effects', :aggregate_failures do
    parent = Fabricate(:status, visibility: :public)
    params[:in_reply_to_id] = parent.id.to_s
    ApplicationRecord.connection_pool.release_connection
    expect(NativeStatusCreationQueries::InsertStandalonePlainReply).to receive(:call).once.and_call_original
    expect(NativeStatusCreationQueries::InsertStandalonePoll).to receive(:call).once.and_call_original
    expect(NativeStatusCreationQueries::LinkStandalonePoll).to receive(:call).once.and_call_original
    expect(NativeStatusCreationQueries::InsertRootConversation).not_to receive(:call)
    expect(PollExpirationNotifyWorker).to receive(:perform_at).once.and_wrap_original do |enqueue, expires_at, poll_id|
      expect(ActivityPub::DistributionWorker.jobs.size).to eq(1)
      expect(Poll.find(poll_id).status).to have_attributes(in_reply_to_id: parent.id, conversation_id: parent.conversation_id, poll_id:)
      ApplicationRecord.connection_pool.release_connection
      enqueue.call(expires_at, poll_id)
    end

    post '/api/v1/statuses', headers: headers, params: params, as: :json

    expect(response).to have_http_status(:ok)
    reply = user.account.statuses.sole
    expect(reply).to have_attributes(in_reply_to_id: parent.id, conversation_id: parent.conversation_id)
    expect(parent.reload.replies_count).to eq(1)
    expect(response.parsed_body).to include(in_reply_to_id: parent.id.to_s, poll: include(id: reply.poll_id.to_s))
    expect(reply.poll.options).to eq(poll_options)
  end

  it 'retains the same not-found response for an inaccessible parent with a poll' do
    parent = Fabricate(:status, visibility: :private)
    ApplicationRecord.connection_pool.release_connection
    expect(NativeStatusCreationQueries::InsertStandalonePoll).not_to receive(:call)

    post '/api/v1/statuses', headers: headers, params: params.merge(in_reply_to_id: parent.id.to_s), as: :json

    expect(response).to have_http_status(:not_found)
    expect(user.account.statuses).to be_empty
  end

  it 'leaves poll-and-tag on the stock writer and persists both children' do
    expect(HomeTimelineDatabase).not_to receive(:with_status_creation_writer)
    expect(NativeStatusCreationQueries::RenderPoll).not_to receive(:call)

    post '/api/v1/statuses', headers: headers, params: params.merge(status: 'A poll with a ＃topic'), as: :json

    expect(response).to have_http_status(:ok)
    status = user.account.statuses.sole
    expect(status.poll.options).to eq(poll_options)
    expect(status.tags.pluck(:name)).to eq(['topic'])
    expect(PollExpirationNotifyWorker.jobs.pluck('args')).to eq([[status.poll_id]])
  end

  it 'rolls back the transaction and the rate limit after a poll write failure, without retrying' do
    expect(PostStatusService::ImmediateCreation).not_to receive(:call)
    expect(NativeStatusCreationQueries::LinkStandalonePoll).to receive(:call).once.and_wrap_original do |link, db, **binds|
      link.call(db, **binds)
      db.pg.exec('SELECT 1 / 0')
    end
    limiter = RateLimiter.new(user.account, family: :statuses)
    counts = -> { [Status.count, Poll.count, Conversation.count, limiter.to_headers.fetch('X-RateLimit-Remaining')] }
    before = counts.call
    ApplicationRecord.connection_pool.release_connection

    expect do
      post '/api/v1/statuses', headers: headers, params: params, as: :json
    end.to raise_error(PG::DivisionByZero)

    expect(counts.call).to eq(before)
    expect(TriggerWebhookWorker.jobs.pluck('args').map(&:first)).not_to include('status.created')
    expect(PollExpirationNotifyWorker.jobs).to be_empty
  end
end
