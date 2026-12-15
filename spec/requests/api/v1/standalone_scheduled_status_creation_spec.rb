# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Scheduling status creation', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:statuses'

  let(:text) { '  Plain text for later  ' }
  let(:scheduled_at) { 2.hours.from_now.change(usec: 123_456).iso8601(6) }
  let(:params) { { status: text, scheduled_at: scheduled_at, visibility: 'public', language: 'en' } }

  before { @conversation_count = Conversation.count }

  it 'stores the scheduled payload, not a conversation, status, or immediate jobs', :aggregate_failures do
    request_schedule

    expect(response).to have_http_status(:ok)
    body = response.parsed_body
    row = NativeScheduledStatus.find_owned!(user.account_id, body.fetch(:id))
    expect(row).to have_attributes(account_id: user.account_id, scheduled_at: Time.iso8601(scheduled_at))
    expect(body).to include(id: row.id.to_s, media_attachments: [], params: include(text: text, application_id: token.application_id, with_rate_limit: false))
    expect(row.params).to include('text' => text, 'application_id' => token.application_id, 'scheduled_at' => nil, 'idempotency' => nil, 'with_rate_limit' => false)
    expect(row.params.keys.grep(/\Anative_/)).to be_empty
    expect_no_post_effects
  end

  it 'rejects a time less than five minutes away without writing a draft' do
    expect(NativeScheduledStatusQueries::Insert).not_to receive(:call)

    request_schedule(params.merge(scheduled_at: 4.minutes.from_now.iso8601))

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to include(error: 'Validation failed: Scheduled at date must be in the future')
    expect(scheduled_status_count(user.account)).to eq(0)
    expect_no_post_effects
  end

  it 'validates text and nested poll fields before entering scheduled persistence', :aggregate_failures do
    expect(NativeScheduledStatusQueries::Insert).not_to receive(:call)
    request_schedule(params.merge(status: 'a' * (StatusLengthValidator::MAX_CHARS + 1)))
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body.fetch(:error)).to be_present

    request_schedule(params.merge(poll: { options: %w(Same Same), expires_in: 60 }))
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body.fetch(:error)).to eq('Record invalid')

    request_schedule(params.merge(poll: { options: %w(Same Same), expires_in: 3600 }))
    expect(response).to have_http_status(:unprocessable_content)
    request_schedule(params.merge(poll: { options: %w(One Two), expires_in: 60 }))
    expect(response).to have_http_status(:unprocessable_content)
    expect(scheduled_status_count(user.account)).to eq(0)
    expect(Poll.where(account_id: user.account_id)).to be_empty
  end

  it 'rolls back a failed insert without retrying or retaining an upload reservation', :aggregate_failures do
    media = Fabricate(:media_attachment, account: user.account)
    expect(NativeScheduledStatusQueries::Insert).to receive(:call).once.and_wrap_original do |insert, db, **binds|
      insert.call(db, **binds)
      db.pg.exec('SELECT 1 / 0')
    end

    expect { request_schedule(params.merge(media_ids: [media.id.to_s])) }.to raise_error(PG::DivisionByZero)
    expect(scheduled_status_count(user.account)).to eq(0)
    expect(media.reload).to have_attributes(status_id: nil, scheduled_status_id: nil)
    expect_no_post_effects
  end

  it 'rolls back the schedule, upload and effects with an enclosing transaction', :aggregate_failures do
    media = Fabricate(:media_attachment, account: user.account)

    Account.transaction do
      result = PostStatusService.new.call(user.account, text:, scheduled_at:, visibility: 'public', media_ids: [media.id.to_s])
      expect(result).to be_persisted
      expect(media.reload.scheduled_status_id).to eq(result.id)
      expect(scheduled_status_count(user.account)).to eq(1)
      raise ActiveRecord::Rollback
    end

    expect(scheduled_status_count(user.account)).to eq(0)
    expect(media.reload).to have_attributes(status_id: nil, scheduled_status_id: nil)
    expect_no_post_effects
  end

  it 'reserves owned attachments, prevents a second use, and releases them on cancellation', :aggregate_failures do
    media = Fabricate(:media_attachment, account: user.account)
    body = params.merge(media_ids: [media.id.to_s])
    request_schedule(body)

    expect(response).to have_http_status(:ok)
    id = response.parsed_body.fetch(:id).to_i
    expect(response.parsed_body.fetch(:media_attachments).pluck(:id)).to eq([media.id.to_s])
    expect(media.reload).to have_attributes(status_id: nil, scheduled_status_id: id)

    request_schedule(body)
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body.fetch(:error)).to eq(I18n.t('media_attachments.validations.not_found', ids: media.id.to_s))
    expect(scheduled_status_count(user.account)).to eq(1)
    expect(NativeScheduledStatus.find_owned!(user.account_id, id).media_attachments.pluck(:id)).to eq([media.id])

    delete "/api/v1/scheduled_statuses/#{id}", headers: headers
    expect(response).to have_http_status(:ok)
    expect(media.reload.scheduled_status_id).to be_nil
    expect_no_post_effects
  end

  it 'publishes a valid scheduled poll only once and does not restart its expiry while waiting', :aggregate_failures do
    request_schedule(params.merge(poll: { options: ['One', 'Two'], expires_in: 3600 }))
    expect(response).to have_http_status(:ok)
    id = response.parsed_body.fetch(:id).to_i
    expect(Poll.where(account_id: user.account_id)).to be_empty
    expect(PollExpirationNotifyWorker.jobs).to be_empty

    travel_to(Time.iso8601(scheduled_at)) do
      worker = PublishScheduledStatusWorker.new
      worker.perform(id)
      post = Status.account_feed_statuses(user.account.id, limit: 2).sole
      expect(post.poll).to have_attributes(options: %w(One Two), expires_at: 1.hour.from_now.floor(6))
      expect(PollExpirationNotifyWorker).to have_enqueued_sidekiq_job(post.poll_id)
      expect(worker.perform(id)).to be true
      expect(Status.account_feed_statuses(user.account.id, limit: 2).map(&:id)).to eq([post.id])
      expect(PollExpirationNotifyWorker.jobs.size).to eq(1)
    end
  end

  it 'cannot insert a schedule through the read-only sidecar', :aggregate_failures do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    expect do
      HomeTimelineDatabase.with do |db|
        NativeScheduledStatusQueries::Insert.call(db, account_id: user.account_id, params: {}, scheduled_at: Time.iso8601(scheduled_at))
      end
    end.to raise_error(ActiveRecord::ReadOnlyError)

    expect(scheduled_status_count(user.account)).to eq(0)
  end

  private

  def request_schedule(body = params)
    post '/api/v1/statuses', headers: headers, params: body, as: :json
  end

  def expect_no_post_effects
    expect(Status.kept_count_for_account(user.account_id)).to eq(0)
    expect(Conversation.count).to eq(@conversation_count)
    expect(TriggerWebhookWorker.jobs.pluck('args').map(&:first)).not_to include('status.created')
    expect(ActivityPub::DistributionWorker.jobs).to be_empty
    expect(DistributionWorker.jobs).to be_empty
    expect(LinkCrawlWorker.jobs).to be_empty
  end
end
