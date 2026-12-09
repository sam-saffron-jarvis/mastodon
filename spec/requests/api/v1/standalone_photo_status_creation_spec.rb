# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Standalone photo status creation', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication'

  let(:scopes) { 'write:statuses' }
  let(:photo) do
    MediaAttachment.create!(account: user.account, file_file_name: 'fixture.jpg', file_content_type: 'image/jpeg',
                            file_file_size: 64, file_updated_at: 1.day.ago, description: 'Alt text',
                            file_meta: { 'small' => { 'width' => 12 }, 'original' => { 'width' => 24 } },
                            created_at: 1.day.ago, updated_at: 1.day.ago)
  end
  let(:payload) { { status: 'Local photo', media_ids: [photo.id.to_s] } }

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

  before { headers }

  def create_status(params = payload)
    ApplicationRecord.connection_pool.release_connection
    post '/api/v1/statuses', headers: headers, params: params, as: :json
  end

  it 'attaches by the stock integer cast and renders the stock photo without Rails SQL, instantiation or a writer checkout', :aggregate_failures do
    original = photo.reload.attributes
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', kind_of(Integer)).ordered.and_call_original
    expect(Rails.cache).to receive(:delete).with(%r{\Av3:statuses/\d+\z}).ordered.and_call_original
    expect(LinkCrawlWorker).to receive(:perform_async).with(kind_of(Integer)).ordered.and_call_original
    expect(DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).ordered.and_call_original
    expect(ActivityPub::DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).ordered.and_call_original

    attach = NativeStatusCreationQueries::AttachPhoto.variant(:timestamp)
    allow(ActiveRecord::Base).to receive(:clear_query_caches_for_current_thread).and_call_original
    allow(attach).to receive(:call).and_wrap_original do |query, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      expect(ActiveRecord::Base).to have_received(:clear_query_caches_for_current_thread).at_least(:once)
      query.call(db, **binds)
    end
    pool = ApplicationRecord.connection_pool
    writer_checkouts = []
    allow(pool).to receive(:checkout).and_wrap_original do |checkout, *args|
      frame = caller_locations.find { |location| location.base_label == 'create_photo' && location.path.end_with?('post_status_service/standalone_plain_creation.rb') }
      writer_checkouts << frame if frame
      checkout.call(*args)
    end
    events = capture_notifications(/\A(?:sql\.(?:active_record|qsql)|instantiation\.active_record)\z/) do
      create_status(payload.merge(media_ids: [" #{photo.id}suffix"]))
    end

    expect(response).to have_http_status(:ok)
    expect(writer_checkouts).to be_empty
    expect(events.reject { |event| event.name == 'sql.qsql' || event.payload[:name] == 'SCHEMA' }).to be_empty
    expected_labels = %w(FindUnattachedPhoto InsertRootConversation InsertStandalonePlainStatus[photo] AttachPhoto[timestamp] LinkRootConversation[timestamp] IncrementAccountStatusCount StoreLocalUri)
    labels = events.filter_map { |event| event.payload[:label]&.delete_prefix('NativeStatusCreationQueries::') }
    expect(labels.select { |label| expected_labels.include?(label) }).to eq(expected_labels)
    expect(ApplicationRecord.connection_pool.active_connection?).to be_falsey

    status = user.account.statuses.sole
    expect(status).to have_attributes(ordered_media_attachment_ids: [photo.id], uri: be_present)
    expect(status.conversation.parent_status_id).to eq(status.id)
    expect(photo.reload).to have_attributes(status_id: status.id, scheduled_status_id: nil, updated_at: be >= status.created_at)
    expect(photo.updated_at).to be > original.fetch('updated_at')
    expect(photo.attributes.except('status_id', 'updated_at')).to eq(original.except('status_id', 'updated_at'))
    stock_json = ActiveModelSerializers::SerializableResource.new(photo, serializer: REST::MediaAttachmentSerializer).to_json
    expect(JSON.parse(response.body).fetch('media_attachments')).to eq([JSON.parse(stock_json)])
  end

  it 'keeps an in-progress attachment on the stock validation path' do
    photo.update_column(:processing, :queued)
    expect(HomeTimelineDatabase).not_to receive(:with_status_photo_creation_writer)

    create_status

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body[:error]).to eq(I18n.t('media_attachments.validations.not_ready'))
    expect(photo.reload.status_id).to be_nil
  end

  it 'rejects a foreign attachment with the stock not-found error' do
    photo.update_column(:account_id, Fabricate(:account).id)
    expect(HomeTimelineDatabase).not_to receive(:with_status_photo_creation_writer)

    create_status

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body[:error]).to eq(I18n.t('media_attachments.validations.not_found', ids: photo.id.to_s))
    expect(photo.reload.status_id).to be_nil
  end

  it 'does not steal an attachment that already belongs to a status' do
    previous = Fabricate(:status, account: user.account)
    photo.update_column(:status_id, previous.id)
    expect(HomeTimelineDatabase).not_to receive(:with_status_photo_creation_writer)

    create_status

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body[:error]).to eq(I18n.t('media_attachments.validations.not_found', ids: photo.id.to_s))
    expect(photo.reload.status_id).to eq(previous.id)
  end

  it 'keeps rich mixes out of the photo writer' do
    expect(NativeStatusCreationQueries::FindUnattachedPhoto).not_to receive(:call)

    create_status(payload.merge(spoiler_text: 'CW'))

    expect(response).to have_http_status(:ok)
    expect(photo.reload.status_id.to_s).to eq(response.parsed_body[:id])
  end

  def after_photo_read(&interleave)
    allow(NativeStatusCreationQueries::FindUnattachedPhoto).to receive(:call).and_wrap_original do |query, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
      row = query.call(db, **binds)
      interleave.call(row)
      row
    end
  end

  it 'lets both requests succeed when both read the photo before either writes', :aggregate_failures do
    params = payload
    other_session = open_session
    other_session.https!
    other_session.host! Rails.configuration.x.local_domain
    reads = []
    expect(PostStatusService::ImmediateCreation).not_to receive(:call)
    after_photo_read do |row|
      reads << row.status_id
      if reads.size == 1
        other_session.post '/api/v1/statuses', headers: headers, params: params.merge(status: 'The first update'), as: :json
      end
    end

    create_status(params)

    expect(reads).to eq([nil, nil])
    expect(other_session.response).to have_http_status(:ok)
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body[:id]).not_to eq(other_session.response.parsed_body[:id])
    expect(user.account.statuses.pluck(:text)).to contain_exactly('Local photo', 'The first update')
    expect(photo.reload.status_id.to_s).to eq(response.parsed_body[:id])
  end

  it 'keeps the status and its in-memory attachment when the row is deleted after the read', :aggregate_failures do
    params = payload
    expect(PostStatusService::ImmediateCreation).not_to receive(:call)
    expect(Rails.cache).not_to receive(:delete).with(%r{\Av3:statuses/\d+\z})
    expect(ActivityPub::DistributionWorker).to receive(:perform_async).with(kind_of(Integer)).and_call_original
    after_photo_read { |row| MediaAttachment.where(id: row.id).delete_all }

    create_status(params)

    expect(response).to have_http_status(:ok)
    status = user.account.statuses.sole
    expect(status.ordered_media_attachment_ids).to eq([photo.id])
    expect(status.media_attachments).to be_empty
    expect(response.parsed_body[:media_attachments]).to contain_exactly(include(id: photo.id.to_s))
  end

  it 'updates by the loaded primary key without overwriting other edits made after the read', :aggregate_failures do
    travel_to(Time.current.change(usec: 0)) do
      params = payload
      photo.update_column(:updated_at, Time.current)
      reassigned_at = 2.minutes.from_now
      new_owner = Fabricate(:account)
      expect(NativeStatusCreationQueries::AttachPhoto).to receive(:call).once.and_call_original
      after_photo_read do |row|
        MediaAttachment.where(id: row.id).update_all(account_id: new_owner.id, description: 'Edited concurrently', updated_at: reassigned_at)
      end

      create_status(params)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body[:media_attachments]).to contain_exactly(include(description: 'Alt text'))
      expect(photo.reload).to have_attributes(account_id: new_owner.id, description: 'Edited concurrently', updated_at: reassigned_at,
                                             status_id: response.parsed_body[:id].to_i)
    end
  end

  it 'uses the same validated snapshot when unsupported media falls back to Rails' do
    params = payload
    # NULL processing is a valid legacy attachment for stock, not for the direct writer.
    photo.update_column(:processing, nil)
    previous = Fabricate(:status, account: user.account)
    expect(HomeTimelineDatabase).not_to receive(:with_status_photo_creation_writer)
    after_photo_read { |row| MediaAttachment.where(id: row.id).update_all(status_id: previous.id) }

    create_status(params)

    expect(response).to have_http_status(:ok)
    expect(photo.reload.status_id.to_s).to eq(response.parsed_body[:id])
  end

  it 'rolls back the media and root rows, compensates the rate and never retries if the link fails' do
    params = payload
    rate = RateLimiter.new(user.account, family: :statuses)
    remaining = rate.to_headers['X-RateLimit-Remaining']
    expect(PostStatusService::ImmediateCreation).not_to receive(:call)
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    expect(Rails.cache).not_to receive(:delete).with(%r{\Av3:statuses/\d+\z})
    expect(NativeStatusCreationQueries::LinkRootConversation.variant(:timestamp)).to receive(:call).once do |db, **|
      db.pg.exec('SELECT 1 / 0')
    end

    expect { create_status(params) }.to raise_error(PG::DivisionByZero)

    expect(user.account.statuses).not_to exist
    expect(Conversation.where(parent_account_id: user.account_id)).not_to exist
    expect(photo.reload.status_id).to be_nil
    expect(rate.to_headers['X-RateLimit-Remaining']).to eq(remaining)
  end

  it 'does not replay or compensate a commit with an unknown result' do
    params = payload
    rate = RateLimiter.new(user.account, family: :statuses)
    remaining = rate.to_headers['X-RateLimit-Remaining'].to_i
    expect(PostStatusService::ImmediateCreation).not_to receive(:call)
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    allow(HomeTimelineDatabase).to receive(:with_status_photo_creation_writer).and_wrap_original do |writer, &write|
      writer.call do |db|
        allow(db).to receive(:transaction).and_wrap_original do |transaction, &block|
          transaction.call(&block)
          raise PG::ConnectionBad, 'lost COMMIT acknowledgement'
        end
        write.call(db)
      end
    end

    expect { create_status(params) }.to raise_error(PG::ConnectionBad, 'lost COMMIT acknowledgement')

    expect(photo.reload.status_id).to eq(user.account.statuses.sole.id)
    expect(rate.to_headers['X-RateLimit-Remaining'].to_i).to eq(remaining - 1)
  end
end
