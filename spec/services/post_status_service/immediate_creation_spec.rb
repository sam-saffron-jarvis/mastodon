# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PostStatusService::ImmediateCreation do
  let(:account) { Fabricate(:account) }
  let(:media) { Fabricate(:media_attachment, account: account) }
  let(:attributes) do
    {
      text: '  Local post  ',
      media_attachments: [media],
      ordered_media_attachment_ids: [media.id],
      poll_attributes: { account: account, expires_in: 1.hour.to_i, options: %w(Yes No), voters_count: 0 },
      visibility: :public,
    }
  end

  it 'persists nested children with the account inverse without dispatching the post' do
    account.statuses.load
    status = nil

    expect do
      status = described_class.call(account, attributes, allowed_mentions: nil, quoted_status: nil, visibility: :public)
    end.to not_change(DistributionWorker.jobs, :size)
      .and not_change(LinkCrawlWorker.jobs, :size)
      .and not_change(ActivityPub::DistributionWorker.jobs, :size)

    expect(account.statuses.last).to equal(status)
    expect(status.account).to equal(account)
    expect(status).to have_attributes(text: 'Local post', poll_id: status.poll.id)
    expect(status.conversation.reload.parent_status_id).to eq(status.id)
    expect(media.reload.status_id).to eq(status.id)
  end

  it 'skips empty scanners only for a new plain request' do
    allow(ProcessMentionsService).to receive(:new).and_call_original
    allow(ProcessLinksService).to receive(:new).and_call_original

    status = described_class.call(account, { text: '  Plain text  ' }, allowed_mentions: nil, quoted_status: nil, visibility: :public, native_plain_commit: true)

    expect(status).to have_attributes(text: 'Plain text', mentions: be_empty, tagged_objects: be_empty)
    expect(ProcessMentionsService).not_to have_received(:new)
    expect(ProcessLinksService).not_to have_received(:new)
  end

  it 'does not skip mention safety if the plain hint is set on a rich status' do
    mentioned = Fabricate(:user).account

    expect do
      described_class.call(account, { text: "Hello @#{mentioned.username}" }, allowed_mentions: [], quoted_status: nil, visibility: :public, native_plain_commit: true)
    end.to raise_error(PostStatusService::UnexpectedMentionsError)
  end

  it 'uses stock insertion when a post attaches media even if the plain hint is set' do
    allow(NativeStatusCreationQueries::InsertPlainStatus).to receive(:call).and_call_original

    status = described_class.call(account, attributes.except(:poll_attributes), allowed_mentions: nil, quoted_status: nil,
                                  visibility: :public, native_plain_commit: true)

    expect(media.reload.status_id).to eq(status.id)
    expect(NativeStatusCreationQueries::InsertPlainStatus).not_to have_received(:call)
  end

  it 'keeps a reply on its existing conversation even when given the plain hint' do
    thread = Fabricate(:status)
    events = capture_notifications('sql.qsql') do
      status = described_class.call(account, { text: 'Reply draft', ordered_media_attachment_ids: [], thread: thread },
                                    allowed_mentions: nil, quoted_status: nil, visibility: :public, native_plain_commit: true)
      expect(status.conversation_id).to eq(thread.conversation_id)
    end

    expect(events.map { |event| event.payload[:label] }).not_to include(a_string_matching(/\ANativeStatusCreationQueries::(?:InsertRootConversation|LinkRootConversation)/))
  end

  it 'rolls back the plain insert with its conversation in the caller transaction' do
    allow(NativeStatusCreationQueries::InsertPlainStatus).to receive(:call).and_call_original

    events = capture_notifications('sql.qsql') do
      expect do
        ApplicationRecord.transaction(requires_new: true) do
          status = described_class.call(account, { text: 'Plain draft', ordered_media_attachment_ids: [] },
                                        allowed_mentions: nil, quoted_status: nil, visibility: :public, native_plain_commit: true)
          expect(status).to be_persisted
          expect(status.conversation.parent_status_id).to eq(status.id)
          raise ActiveRecord::Rollback
        end
      end.to not_change(Status, :count).and not_change(Conversation, :count)
    end

    expect(events.map { |event| event.payload[:label] }).to include('NativeStatusCreationQueries::InsertRootConversation',
                                                                 a_string_matching(/\ANativeStatusCreationQueries::LinkRootConversation/))
    expect(NativeStatusCreationQueries::InsertPlainStatus).to have_received(:call).once
  end

  it 'translates a native INSERT constraint failure and rolls back the conversation' do
    account
    allow(NativeStatusCreationQueries::InsertPlainStatus).to receive(:call).and_wrap_original do |query, db, **binds|
      query.call(db, **binds.merge(text: nil))
    end

    expect do
      expect do
        ApplicationRecord.transaction(requires_new: true) do
          described_class.call(account, { text: 'Valid before insertion', ordered_media_attachment_ids: [] },
                                allowed_mentions: nil, quoted_status: nil, visibility: :public, native_plain_commit: true)
        end
      end.to raise_error(ActiveRecord::NotNullViolation) { |error| expect(error.sql).to include('INSERT INTO statuses') }
    end.to not_change(Status, :count).and not_change(Conversation, :count)
  end

  it 'does not commit the status or its children when a caller rolls back a savepoint' do
    attributes # Create fixture media outside the savepoint.

    expect do
      ApplicationRecord.transaction(requires_new: true) do
        described_class.call(account, attributes, allowed_mentions: nil, quoted_status: nil, visibility: :public)
        raise ActiveRecord::Rollback
      end
    end.to not_change(Status, :count)
      .and not_change(Poll, :count)
      .and not_change(Conversation, :count)

    expect(media.reload.status_id).to be_nil
  end
end
