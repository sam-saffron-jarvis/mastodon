# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Post creation with owned uploads', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:statuses'

  let(:photo) { photo_upload(description: 'Alt text') }
  let(:payload) { { status: 'Local photo', media_ids: [photo.id.to_s] } }

  it 'attaches the photo by numeric ID and keeps metadata and response fields', :aggregate_failures do
    original = photo.reload.attributes
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', kind_of(Integer)).ordered.and_call_original
    expect(LinkCrawlWorker).to receive(:perform_async).with(kind_of(Integer)).ordered.and_call_original
    expect(DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).ordered.and_call_original
    expect(ActivityPub::DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).ordered.and_call_original

    create_status(payload.merge(media_ids: [" #{photo.id}suffix"]))

    expect(response).to have_http_status(:ok)
    status = Status.account_feed_statuses(user.account.id, limit: 2).sole
    expect(status).to have_attributes(ordered_media_attachment_ids: [photo.id], uri: be_present)
    expect(status.conversation.parent_status_id).to eq(status.id)
    expect(photo.reload).to have_attributes(status_id: status.id, scheduled_status_id: nil, updated_at: be >= status.created_at)
    expect(photo.updated_at).to be > original.fetch('updated_at')
    expect(photo.attributes.except('status_id', 'updated_at')).to eq(original.except('status_id', 'updated_at'))
    serialized = ActiveModelSerializers::SerializableResource.new(photo, serializer: REST::MediaAttachmentSerializer).to_json
    expect(JSON.parse(response.body).fetch('media_attachments')).to eq([JSON.parse(serialized)])
  end

  it 'keeps client ordering across multiple uploads' do
    second = photo_upload(description: 'Second upload')
    create_status(payload.merge(media_ids: [second.id.to_s, photo.id.to_s]))

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch(:media_attachments).pluck(:id)).to eq([second.id.to_s, photo.id.to_s])
    expect(Status.account_feed_statuses(user.account.id, limit: 2).sole.ordered_media_attachment_ids).to eq([second.id, photo.id])
  end

  it 'rejects queued, excessive, and mixed audio or video uploads without persistence', :aggregate_failures do
    photo.update_column(:processing, :queued)
    create_status
    expect_error('not_ready')

    too_many = Array.new(Status::MEDIA_ATTACHMENTS_LIMIT + 1, photo.id.to_s)
    create_status(payload.merge(media_ids: too_many))
    expect_error('too_many')

    photo.update_column(:processing, :complete)
    video = photo_upload(type: :video)
    create_status(payload.merge(media_ids: [photo.id.to_s, video.id.to_s]))
    expect_error('images_and_video')
    expect(Status.kept_count_for_account(user.account.id)).to eq(0)
    expect(photo.reload.status_id).to be_nil
    expect(video.reload.status_id).to be_nil
  end

  it 'rejects another owner’s upload and one already attached to their status', :aggregate_failures do
    other = Fabricate(:account)
    photo.update_column(:account_id, other.id)
    create_status
    expect_error('not_found', ids: photo.id.to_s)
    expect(photo.reload.status_id).to be_nil

    existing = Fabricate(:status, account: user.account)
    photo.update_column(:account_id, user.account_id)
    photo.update_column(:status_id, existing.id)
    create_status
    expect_error('not_found', ids: photo.id.to_s)
    expect(photo.reload.status_id).to eq(existing.id)
    expect(Status.account_feed_statuses(user.account.id, limit: 2).map(&:id)).to eq([existing.id])
  end

  it 'does not steal an upload claimed after its initial read', :aggregate_failures do
    request = payload
    other = open_session
    after_initial_upload_read do
      other.post '/api/v1/statuses', headers: headers, params: request.merge(status: 'The earlier claim'), as: :json
    end

    create_status(request)

    expect(other.response).to have_http_status(:ok)
    expect_error('not_found', ids: photo.id.to_s)
    winner = Status.account_feed_statuses(user.account.id, limit: 2).sole
    expect(winner.text).to eq('The earlier claim')
    expect(photo.reload.status_id).to eq(winner.id)
    expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to include([winner.id])
  end

  it 'rejects a row that was removed or reassigned after the first read', :aggregate_failures do
    other = Fabricate(:account)
    after_initial_upload_read { photo.update_column(:account_id, other.id) }
    create_status
    expect_error('not_found', ids: photo.id.to_s)
    expect(photo.reload).to have_attributes(account_id: other.id, status_id: nil)

    photo.update_column(:account_id, user.account_id)
    after_initial_upload_read { MediaAttachment.where(id: photo.id).delete_all }
    create_status
    expect_error('not_found', ids: photo.id.to_s)
    expect(Status.kept_count_for_account(user.account.id)).to eq(0)
  end

  it 'does not overwrite concurrent edits between the first read and the locked claim', :aggregate_failures do
    after_initial_upload_read { photo.update_column(:description, 'Updated before claim') }

    create_status

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch(:media_attachments)).to contain_exactly(include(description: 'Updated before claim'))
    expect(photo.reload).to have_attributes(description: 'Updated before claim', status_id: Status.account_feed_statuses(user.account.id, limit: 2).sole.id)
  end

  it 'rolls back the attachment and root rows when the attachment write fails', :aggregate_failures do
    request = payload
    rate = RateLimiter.new(user.account, family: :statuses)
    remaining = rate.to_headers.fetch('X-RateLimit-Remaining')
    conversations = Conversation.count
    expect(StatusGraphQueries::AttachMediaAttachment.variant(:timestamp)).to receive(:call).once.and_wrap_original do |attach, db, **binds|
      attach.call(db, **binds)
      db.pg.exec('SELECT 1 / 0')
    end

    expect { create_status(request) }.to raise_error(PG::DivisionByZero)
    expect(Status.kept_count_for_account(user.account.id)).to eq(0)
    expect(Conversation.count).to eq(conversations)
    expect(photo.reload.status_id).to be_nil
    expect(rate.to_headers.fetch('X-RateLimit-Remaining')).to eq(remaining)
    expect(ActivityPub::DistributionWorker.jobs).to be_empty
  end

  it 'does not submit the photo again or enqueue delivery after an unacknowledged COMMIT', :aggregate_failures do
    request = payload
    expect(StatusGraphQueries::AttachMediaAttachment.variant(:timestamp)).to receive(:call).once.and_wrap_original do |attach, db, **binds|
      attach.call(db, **binds).tap do
        connection = ApplicationRecord.connection_pool.active_connection
        pending = true
        allow(connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
          commit.call.tap do
            next unless pending

            pending = false
            raise Mastodon::Persistence::ConnectionFailed, 'lost photo COMMIT acknowledgement'
          end
        end
      end
    end

    expect { create_status(request) }.to raise_error(Mastodon::Persistence::ConnectionFailed, /lost photo COMMIT/)
    expect(photo.reload.status_id).to eq(Status.account_feed_statuses(user.account.id, limit: 2).sole.id)
    expect(ActivityPub::DistributionWorker.jobs).to be_empty
    expect(TriggerWebhookWorker.jobs.pluck('args').map(&:first)).not_to include('status.created')
  end

  private

  def photo_upload(**options)
    MediaAttachment.create!(account: user.account, file_file_name: 'fixture.jpg', file_content_type: 'image/jpeg',
                            file_file_size: 64, file_updated_at: 1.day.ago, file_meta: { 'small' => { 'width' => 12 } },
                            created_at: 1.day.ago, updated_at: 1.day.ago, **options)
  end

  def create_status(params = payload)
    post '/api/v1/statuses', headers: headers, params: params, as: :json
  end

  def after_initial_upload_read(&change)
    pending = true
    allow(StatusGraphQueries::UnattachedMediaForAccount).to receive(:call).and_wrap_original do |query, db, **binds|
      query.call(db, **binds).tap do
        next unless pending

        pending = false
        change.call
      end
    end
  end

  def expect_error(label, **options)
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body.fetch(:error)).to eq(I18n.t("media_attachments.validations.#{label}", **options))
  end
end
