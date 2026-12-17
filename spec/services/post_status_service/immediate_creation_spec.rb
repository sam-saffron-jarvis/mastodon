# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Posting::Create do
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
    status = nil

    expect do
      status = described_class.call(account, attributes, allowed_mentions: nil, quoted_status: nil, visibility: :public)
    end.to not_change(DistributionWorker.jobs, :size)
      .and not_change(LinkCrawlWorker.jobs, :size)
      .and not_change(ActivityPub::DistributionWorker.jobs, :size)

    expect(Status.latest_for_account(account.id)).to eq(status)
    expect(status.account).to equal(account)
    expect(status).to have_attributes(text: 'Local post', poll_id: status.poll.id)
    expect(status.conversation.reload.parent_status_id).to eq(status.id)
    expect(media.reload.status_id).to eq(status.id)
  end

  it 'does not relink already-owned uploads and polls on a later status save', :aggregate_failures do
    status = described_class.call(account, attributes, allowed_mentions: nil, quoted_status: nil, visibility: :public)
    poll_id = status.poll_id
    expect(StatusGraphQueries::AttachMediaAttachment.variant(:timestamp)).not_to receive(:call)
    expect(StatusGraphQueries::UpdateStatusPollId).not_to receive(:call)
    expect(StatusGraphQueries::InsertPoll).not_to receive(:call)

    status.text = 'Edited with the same uploads and poll'
    Posting::Revision.commit!(status)

    expect(status.reload.poll_id).to eq(poll_id)
    expect(media.reload.status_id).to eq(status.id)
  end

  it 'keeps a plain new post free of mentions and linked objects' do
    status = described_class.call(account, { text: '  Plain text  ' }, allowed_mentions: nil, quoted_status: nil, visibility: :public)

    expect(status).to have_attributes(text: 'Plain text', mentions: be_empty, tagged_objects: be_empty)
  end

  it 'rejects unexpected mentions before persisting a new status' do
    mentioned = Fabricate(:user).account

    expect do
      described_class.call(account, { text: "Hello @#{mentioned.username}" }, allowed_mentions: [], quoted_status: nil, visibility: :public)
    end.to raise_error(PostStatusService::UnexpectedMentionsError)
  end

  it 'persists both the draft and its media' do
    attributes
    allow(Posting::Queries::InsertStatus).to receive(:call).and_call_original

    status = described_class.call(account, attributes.except(:poll_attributes), allowed_mentions: nil, quoted_status: nil,
                                  visibility: :public)

    expect(media.reload.status_id).to eq(status.id)
    expect(Posting::Queries::InsertStatus).to have_received(:call).once
  end

  it 'keeps a reply on its existing conversation' do
    thread = Fabricate(:status)
    events = capture_notifications('sql.qsql') do
      status = described_class.call(account, { text: 'Reply draft', ordered_media_attachment_ids: [], thread: thread },
                                    allowed_mentions: nil, quoted_status: nil, visibility: :public)
      expect(status.conversation_id).to eq(thread.conversation_id)
    end

    expect(events.map { |event| event.payload[:label] }).not_to include(a_string_matching(/\AStatusGraphQueries::(?:InsertConversation|SetConversationRoot)/))
  end

  it 'rolls back the plain insert with its conversation in the caller transaction' do
    allow(Posting::Queries::InsertStatus).to receive(:call).and_call_original

    events = capture_notifications('sql.qsql') do
      expect do
        ApplicationRecord.transaction(requires_new: true) do
          status = described_class.call(account, { text: 'Plain draft', ordered_media_attachment_ids: [] },
                                        allowed_mentions: nil, quoted_status: nil, visibility: :public)
          expect(status).to be_persisted
          expect(status.conversation.parent_status_id).to eq(status.id)
          raise ActiveRecord::Rollback
        end
      end.to not_change(Status, :count).and not_change(Conversation, :count)
    end

    expect(events.map { |event| event.payload[:label] }).to include('StatusGraphQueries::InsertConversation',
                                                                 'StatusGraphQueries::SetConversationRoot')
    expect(Posting::Queries::InsertStatus).to have_received(:call).once
  end

  it 'translates a native INSERT constraint failure and rolls back the conversation' do
    account
    allow(Posting::Queries::InsertStatus).to receive(:call).and_wrap_original do |query, db, **binds|
      query.call(db, **binds.merge(text: nil))
    end

    expect do
      expect do
        ApplicationRecord.transaction(requires_new: true) do
          described_class.call(account, { text: 'Valid before insertion', ordered_media_attachment_ids: [] },
                                allowed_mentions: nil, quoted_status: nil, visibility: :public)
        end
      end.to raise_error(Mastodon::Persistence::NotNullViolation) { |error| expect(error.message).to include('text') }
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
