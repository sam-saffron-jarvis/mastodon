# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Creating posts with a poll', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:statuses'

  let(:poll_options) { ['Yes, please', 'No "thanks" \\ maybe'] }
  let(:params) do
    { status: '  Which option would you choose?  ', visibility: 'public',
      poll: { options: [" #{poll_options.first} ", ' ', " #{poll_options.last}\t"], expires_in: '3600', multiple: 'true', hide_totals: 'true' } }
  end

  it 'commits the normalized poll and schedules expiry after distribution', :aggregate_failures do
    expect(PollExpirationNotifyWorker).to receive(:perform_at).once.and_wrap_original do |enqueue, expires_at, poll_id|
      expect(ActivityPub::DistributionWorker.jobs.size).to eq(1)
      poll = on_separate_database_connection(ApplicationRecord) { Poll.find(poll_id) }
      expect(poll.account_id).to eq(user.account_id)
      enqueue.call(expires_at, poll_id)
    end

    travel_to(Time.current.change(nsec: 123_456_789), with_usec: true) do
      expires_at = 1.hour.from_now
      create_status

      expect(response).to have_http_status(:ok)
      status = Status.account_feed_statuses(user.account.id, limit: 2).sole
      poll = status.poll
      expect(status).to have_attributes(text: 'Which option would you choose?', poll_id: poll.id, uri: be_present, updated_at: status.created_at)
      expect(status.conversation.parent_status_id).to eq(status.id)
      expect(poll).to have_attributes(status_id: status.id, account_id: status.account_id, options: poll_options, cached_tallies: [0, 0],
                                     voters_count: 0, votes_count: 0, expires_at: expires_at.getutc.floor(6), multiple: true, hide_totals: true)
      expect(response.parsed_body[:poll]).to include(id: poll.id.to_s, expires_at: poll.expires_at.as_json, expired: false, multiple: true,
                                                   votes_count: 0, voters_count: 0, voted: true, own_votes: [],
                                                   options: poll_options.map { |title| { title: title, votes_count: nil } })
      expect(TriggerWebhookWorker.jobs.pluck('args').select { |event, *| event == 'status.created' }).to eq([['status.created', 'Status', status.id]])
      expect(PollExpirationNotifyWorker).to have_enqueued_sidekiq_job(poll.id)
    end
  end

  it 'returns a successful response without a persisted poll or jobs when antispam silently drops it', :aggregate_failures do
    expect(Antispam).to receive(:new).once.and_wrap_original do |build, draft|
      build.call(draft).tap do |antispam|
        allow(antispam).to receive(:local_preflight_check!) { raise Antispam::SilentlyDrop, draft }
      end
    end

    create_status

    expect(response).to have_http_status(:ok)
    expect(Status.kept_count_for_account(user.account.id)).to eq(0)
    expect(Poll.where(account_id: user.account_id)).to be_empty
    expect(PollExpirationNotifyWorker.jobs).to be_empty
    expect(TriggerWebhookWorker.jobs.pluck('args').map(&:first)).not_to include('status.created')
  end

  it 'renders poll filters, cached and uncached emoji, and own votes', :aggregate_failures do
    cached_emoji = Fabricate(:custom_emoji, shortcode: 'cached_poll')
    Fabricate(:custom_emoji, shortcode: 'uncached_poll')
    EntityCache.instance.emoji(cached_emoji.shortcode, nil)
    # Model writes invalidate the emoji cache. Use a historical row change
    # outside the app to exercise a still-live hit and a separate miss.
    ApplicationRecord.with_connection do |connection|
      connection.raw_connection.exec_params('UPDATE custom_emojis SET disabled = TRUE WHERE id = $1', [cached_emoji.id])
    end
    expect(Rails.cache.read(EntityCache.instance.to_key(:emoji, cached_emoji.shortcode, nil))).to include('shortcode' => 'cached_poll')
    FilterRepository.new(user.account).create!(Filters::Category.new(phrase: 'Poll option match', context: %w(home), action: :warn, keywords_attributes: [{ keyword: 'choose blue' }]))

    options = ['choose blue :cached_poll:', 'choose red :uncached_poll:']
    create_status(params.deep_merge(poll: { options: }))

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:filtered]).to contain_exactly(hash_including(keyword_matches: ['choose blue']))
    expect(response.parsed_body[:poll]).to include(own_votes: [])
    expect(response.parsed_body[:poll][:emojis].pluck(:shortcode)).to eq(%w(cached_poll uncached_poll))
    expect(response.parsed_body[:emojis].pluck(:shortcode)).to eq(%w(cached_poll uncached_poll))
    expect(Rails.cache.read(EntityCache.instance.to_key(:emoji, 'uncached_poll', nil))).to include('shortcode' => 'uncached_poll')
  end

  it 'returns nested validation errors for duplicate options and a short duration without persistence', :aggregate_failures do
    create_status(params.merge(poll: { options: [' Same ', 'Same'], expires_in: 60 }))

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body.fetch(:error)).to include(I18n.t('polls.errors.duplicate_options'), I18n.t('polls.errors.duration_too_short'))
    expect(Status.kept_count_for_account(user.account_id)).to eq(0)
    expect(Poll.where(account_id: user.account_id)).not_to exist
    expect(PollExpirationNotifyWorker.jobs).to be_empty
  end

  it 'normalizes explicit null poll flags to false', :aggregate_failures do
    create_status(params.deep_merge(poll: { multiple: nil, hide_totals: nil }))

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch(:poll)).to include(multiple: false)
    expect(Status.account_feed_statuses(user.account.id, limit: 2).sole.poll).to have_attributes(multiple: false, hide_totals: false)
  end

  it 'posts a poll reply in the parent conversation and increments its reply count', :aggregate_failures do
    parent = Fabricate(:status, visibility: :public)
    create_status(params.merge(in_reply_to_id: parent.id.to_s))

    expect(response).to have_http_status(:ok)
    reply = Status.account_feed_statuses(user.account.id, limit: 2).sole
    expect(reply).to have_attributes(in_reply_to_id: parent.id, conversation_id: parent.conversation_id)
    expect(parent.reload.replies_count).to eq(1)
    expect(response.parsed_body).to include(in_reply_to_id: parent.id.to_s, poll: include(id: reply.poll_id.to_s))
    expect(reply.poll.options).to eq(poll_options)
    expect(PollExpirationNotifyWorker).to have_enqueued_sidekiq_job(reply.poll_id)
  end

  it 'does not create a poll or reply for an inaccessible parent', :aggregate_failures do
    parent = Fabricate(:status, visibility: :private)
    create_status(params.merge(in_reply_to_id: parent.id.to_s))

    expect(response).to have_http_status(:not_found)
    expect(Status.kept_count_for_account(user.account.id)).to eq(0)
    expect(Poll.where(account_id: user.account_id)).to be_empty
  end

  it 'persists a hashtag together with a poll and schedules expiry once', :aggregate_failures do
    create_status(params.merge(status: 'A poll with a ＃topic'))

    expect(response).to have_http_status(:ok)
    status = Status.account_feed_statuses(user.account.id, limit: 2).sole
    expect(status.poll.options).to eq(poll_options)
    expect(status.tags.pluck(:name)).to eq(['topic'])
    expect(PollExpirationNotifyWorker.jobs.pluck('args')).to eq([[status.poll_id]])
  end

  it 'rolls back the poll, parent records and quota after a write failure without retrying', :aggregate_failures do
    token
    rate = RateLimiter.new(user.account, family: :statuses)
    counts = -> { [Status.count, Poll.count, Conversation.count, rate.to_headers.fetch('X-RateLimit-Remaining')] }
    before = counts.call
    expect(StatusGraphQueries::UpdateStatusPollId).to receive(:call).once.and_wrap_original do |link, db, **binds|
      link.call(db, **binds)
      db.pg.exec('SELECT 1 / 0')
    end

    expect { create_status }.to raise_error(PG::DivisionByZero)
    expect(counts.call).to eq(before)
    expect(TriggerWebhookWorker.jobs.pluck('args').map(&:first)).not_to include('status.created')
    expect(PollExpirationNotifyWorker.jobs).to be_empty
  end

  private

  def create_status(body = params)
    post '/api/v1/statuses', headers: headers, params: body, as: :json
  end
end
