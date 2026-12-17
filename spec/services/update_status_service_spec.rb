# frozen_string_literal: true

require 'rails_helper'

RSpec.describe UpdateStatusService do
  subject { described_class.new }

  context 'when nothing changes' do
    let!(:status) { Fabricate(:status, text: 'Foo', language: 'en') }

    before do
      allow(ActivityPub::DistributionWorker).to receive(:perform_async)
    end

    it 'does not create an edit or notify anyone' do
      subject.call(status, status.account_id, text: 'Foo')

      expect(status.reload.edits)
        .to be_empty
      expect(ActivityPub::DistributionWorker)
        .to_not have_received(:perform_async)
    end
  end

  context 'when text changes' do
    let(:status) { Fabricate(:status, text: 'Foo') }
    let(:preview_card) { Fabricate(:preview_card) }

    before do
      PreviewCardsStatus.attach!(status: status, preview_card: preview_card)
    end

    it 'updates text, resets card, saves edit history' do
      subject.call(status, status.account_id, text: 'Bar')

      expect(status.reload)
        .to have_attributes(
          text: 'Bar',
          preview_card: be_nil
        )
      expect(status.edits.pluck(:text)).to eq %w(Foo Bar)
    end

    context 'when the status has a quote' do
      before { Fabricate(:quote, status: status) }

      it 'updates text, resets card, saves edit history' do
        subject.call(status, status.account_id, text: 'Bar')

        expect(status.reload)
          .to have_attributes(
            text: 'Bar',
            preview_card: be_nil
          )
        expect(status.edits.pluck(:text)).to eq %w(Foo Bar)
      end
    end

    context 'when the status has a quote and has a spoiler' do
      before { Fabricate(:quote, status: status) }

      it 'updates text, resets card, saves edit history' do
        subject.call(status, status.account_id, spoiler_text: 'Bar', text: '')

        expect(status.reload)
          .to have_attributes(
            text: '',
            spoiler_text: 'Bar',
            preview_card: be_nil
          )
        expect(status.edits.pluck(:text)).to eq ['Foo', '']
      end
    end
  end

  context 'with committed edits', :clean_committed_records, use_transactional_tests: false do
    let(:status) { Fabricate(:status, text: 'Original #before', language: 'en') }

    it 'commits history before recrawling, indexing mentions and distributing', :aggregate_failures do
      status
      expect(LinkCrawlWorker).to receive(:perform_async).with(status.id).once.ordered.and_wrap_original do |enqueue, *args|
        on_separate_database_connection(ApplicationRecord) do
          current = Status.find(status.id)
          expect(current.text).to eq('Changed #after')
          expect(current.edits.pluck(:text)).to eq(['Original #before', 'Changed #after'])
        end
        enqueue.call(*args)
      end
      expect(DistributionWorker).to receive(:perform_async).with(status.id, { 'update' => true }).once.ordered.and_call_original
      expect(ActivityPub::StatusUpdateDistributionWorker).to receive(:perform_async).with(status.id).once.ordered.and_call_original

      ApplicationRecord.transaction do
        subject.call(status, status.account_id, text: 'Changed #after')
        expect(status.edits.pluck(:text)).to eq(['Original #before', 'Changed #after'])
        expect(LinkCrawlWorker).not_to have_enqueued_sidekiq_job
        expect(ActivityPub::StatusUpdateDistributionWorker).not_to have_enqueued_sidekiq_job
      end

      expect(status.reload.tags.map(&:name)).to eq(['after'])
    end

    it 'does not broadcast a rolled back policy change or record a text edit', :aggregate_failures do
      original = status
      expect(DistributionWorker).not_to receive(:perform_async)
      expect(ActivityPub::StatusUpdateDistributionWorker).not_to receive(:perform_async)
      expect(TriggerWebhookWorker).not_to receive(:perform_async)

      ApplicationRecord.transaction do
        policy = InteractionPolicy::POLICY_FLAGS[:followers] << 16
        Posting::Edit.change_quote_policy!(original, policy)
        expect(original.reload.quote_approval_policy).to eq(policy)
        expect(original.edits).to be_empty
        raise ActiveRecord::Rollback
      end

      expect(original.reload.quote_approval_policy).to be_zero
    end

    it 'rolls back history and media changes without emitting edit effects', :aggregate_failures do
      original = status
      media = Fabricate(:media_attachment, account: original.account)
      expect(LinkCrawlWorker).not_to receive(:perform_async)
      expect(PollExpirationNotifyWorker).not_to receive(:perform_at)
      expect(DistributionWorker).not_to receive(:perform_async)
      expect(ActivityPub::StatusUpdateDistributionWorker).not_to receive(:perform_async)
      expect(TriggerWebhookWorker).not_to receive(:perform_async)

      ApplicationRecord.transaction do
        subject.call(original, original.account_id, text: 'Changed', media_ids: [media.id.to_s])
        expect(original.edits.pluck(:text)).to eq(['Original #before', 'Changed'])
        expect(media.reload.status_id).to eq(original.id)
        raise ActiveRecord::Rollback
      end

      expect(original.reload.text).to eq('Original #before')
      expect(original.edits).to be_empty
      expect(media.reload.status_id).to be_nil
    end

    it 'does not rerun the edit or publish effects if COMMIT acknowledgment is lost', :aggregate_failures do
      original = status
      expect(StatusGraphQueries::LockStatus).to receive(:call).with(anything, id: original.id).once.and_call_original
      allow(ApplicationRecord.lease_connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
        commit.call
        raise ActiveRecord::ConnectionFailed, 'lost status edit COMMIT reply'
      end
      expect(LinkCrawlWorker).not_to receive(:perform_async)
      expect(ActivityPub::StatusUpdateDistributionWorker).not_to receive(:perform_async)
      expect(TriggerWebhookWorker).not_to receive(:perform_async)

      expect { subject.call(original, original.account_id, text: 'Changed') }
        .to raise_error(ActiveRecord::ConnectionFailed, 'lost status edit COMMIT reply')
      expect(original.reload.text).to eq('Changed')
      expect(original.edits.pluck(:text)).to eq(['Original #before', 'Changed'])
    end

    it 'snapshots the most recently committed version rather than a stale request object', :aggregate_failures do
      stale_status = status
      status_id = stale_status.id
      on_separate_database_connection(ApplicationRecord) do
        current = Status.find(status_id)
        described_class.new.call(current, current.account_id, text: 'Earlier edit')
      end
      expect(stale_status.text).to eq('Original #before')

      subject.call(stale_status, stale_status.account_id, text: 'Later edit')

      expect(stale_status.reload.text).to eq('Later edit')
      expect(stale_status.edits.pluck(:text)).to eq(['Original #before', 'Earlier edit', 'Later edit'])
    end

    it 'checks existing history without hydrating old revisions to write a new one', :aggregate_failures do
      subject.call(status, status.account_id, text: 'First edit')
      expect(StatusGraphQueries::StatusEditsForStatus).not_to receive(:call)
      expect(Posting::Queries::HasEditHistory).to receive(:call).with(anything, status_id: status.id).once.and_call_original
      expect(Posting::History).to receive(:record_in!).with(anything, anything, status, account_id: status.account_id).once.and_call_original

      expect(subject.call(status, status.account_id, text: 'Second edit')).to have_attributes(text: 'Second edit')
    end

    it 'does not update or create history when a concurrent delete has discarded the loaded post', :aggregate_failures do
      stale_status = status
      status_id = stale_status.id
      on_separate_database_connection(ApplicationRecord) { Posting::Delete.call(Status.find(status_id), redraft: true) }

      expect { subject.call(stale_status, stale_status.account_id, text: 'Must not return') }
        .to raise_error(Mastodon::Persistence::RecordNotFound)
      removed = Status.find_including_discarded!(status_id)
      expect(removed).to have_attributes(text: 'Original #before', discarded?: true)
      expect(removed.edits).to be_empty
      expect(ActivityPub::StatusUpdateDistributionWorker).not_to have_enqueued_sidekiq_job
    end

    it 'rejects media owned by another account without changing the post or history', :aggregate_failures do
      other_media = Fabricate(:media_attachment)

      expect { subject.call(status, status.account_id, text: 'Changed', media_ids: [other_media.id.to_s]) }
        .to raise_error(Mastodon::ValidationError, /#{other_media.id}/)
      expect(status.reload.text).to eq('Original #before')
      expect(status.edits).to be_empty
      expect(other_media.reload.status_id).to be_nil
      expect(ActivityPub::StatusUpdateDistributionWorker).not_to have_enqueued_sidekiq_job
    end
  end

  context 'when content warning changes' do
    let(:status) { Fabricate(:status, text: 'Foo', spoiler_text: '') }
    let(:preview_card) { Fabricate(:preview_card) }

    before do
      PreviewCardsStatus.attach!(status: status, preview_card: preview_card)
    end

    it 'updates content warning and saves history' do
      subject.call(status, status.account_id, text: 'Foo', spoiler_text: 'Bar')

      expect(status.reload.spoiler_text)
        .to eq 'Bar'
      expect(status.edits.pluck(:text, :spoiler_text))
        .to eq [['Foo', ''], ['Foo', 'Bar']]
    end
  end

  context 'when media attachments change' do
    let!(:status) { Fabricate(:status, text: 'Foo') }
    let!(:detached_media_attachment) { Fabricate(:media_attachment, account: status.account) }
    let!(:attached_media_attachment) { Fabricate(:media_attachment, account: status.account) }

    before do
      status.attach_media(detached_media_attachment)
    end

    it 'updates media attachments, handles attachments, saves history' do
      subject.call(status, status.account_id, text: 'Foo', media_ids: [attached_media_attachment.id.to_s])

      expect(status.ordered_media_attachments)
        .to eq [attached_media_attachment]
      expect(detached_media_attachment.reload.status_id)
        .to eq status.id
      expect(attached_media_attachment.reload.status_id)
        .to eq status.id
      expect(status.edits.pluck(:ordered_media_attachment_ids))
        .to eq [[detached_media_attachment.id], [attached_media_attachment.id]]
    end
  end

  context 'when already-attached media changes' do
    let!(:status) { Fabricate(:status, text: 'Foo') }
    let!(:media_attachment) { Fabricate(:media_attachment, account: status.account, description: 'Old description') }

    before do
      status.attach_media(media_attachment)
    end

    it 'does not detach media attachment, updates description, and saves history' do
      subject.call(status, status.account_id, text: 'Foo', media_ids: [media_attachment.id.to_s], media_attributes: [{ id: media_attachment.id, description: 'New description' }])

      expect(media_attachment.reload)
        .to have_attributes(
          status_id: status.id,
          description: 'New description'
        )
      expect(status.edits.map { |edit| edit.ordered_media_attachments.map(&:description) })
        .to eq [['Old description'], ['New description']]
    end
  end

  context 'when poll changes' do
    let(:account) { Fabricate(:account) }
    let!(:status) { Fabricate(:status, text: 'Foo', account: account, poll_attributes: { options: %w(Foo Bar), account: account, multiple: false, hide_totals: false, expires_at: 7.days.from_now }) }
    let!(:poll)   { status.poll }
    let!(:voter) { Fabricate(:account) }

    before do
      status.poll = poll
      Posting::Revision.commit!(status)
      VoteService.new.call(voter, poll, [0])
    end

    it 'updates poll, resets votes, saves history, requeues notifications' do
      subject.call(status, status.account_id, text: 'Foo', poll: { options: %w(Bar Baz Foo), expires_in: 5.days.to_i })

      poll = status.poll.reload

      expect(poll)
        .to have_attributes(
          options: %w(Bar Baz Foo),
          votes_count: 0,
          cached_tallies: [0, 0, 0]
        )
      expect(poll.votes_exist?).to be false

      expect(status.edits.pluck(:poll_options))
        .to eq [%w(Foo Bar), %w(Bar Baz Foo)]

      expect(PollExpirationNotifyWorker)
        .to have_enqueued_sidekiq_job(poll.id).at(poll.expires_at + 5.minutes)
    end
  end

  context 'when mentions in text change' do
    let!(:account) { Fabricate(:account) }
    let!(:alice) { Fabricate(:account, username: 'alice') }
    let!(:bob) { Fabricate(:account, username: 'bob') }
    let!(:status) { PostStatusService.new.call(account, text: 'Hello @alice') }

    it 'changes mentions and keeps old as silent' do
      subject.call(status, status.account_id, text: 'Hello @bob')

      expect(status.active_mentions.pluck(:account_id))
        .to eq [bob.id]
      expect(status.mentions.pluck(:account_id))
        .to contain_exactly(alice.id, bob.id)

      # Going back when a mention was switched to silence should still be possible
      subject.call(status, status.account_id, text: 'Hello @alice')

      expect(status.active_mentions.pluck(:account_id))
        .to eq [alice.id]
      expect(status.mentions.pluck(:account_id))
        .to contain_exactly(alice.id, bob.id)
    end
  end

  context 'when tagged objects in text change' do
    let!(:old_collection) { Fabricate(:collection) }
    let!(:new_collection) { Fabricate(:collection) }

    let!(:account) { Fabricate(:account) }
    let!(:status) { PostStatusService.new.call(account, text: "Check out #{ActivityPub::TagManager.instance.uri_for(old_collection)}") }

    it 'changes tagged objects' do
      expect { subject.call(status, status.account_id, text: "Check out #{ActivityPub::TagManager.instance.uri_for(new_collection)} #{ActivityPub::TagManager.instance.uri_for(new_collection)}") }
        .to change { status.reload.tagged_objects.map(&:object) }.from([old_collection]).to([new_collection])
    end
  end

  context 'when hashtags in text change' do
    let!(:account) { Fabricate(:account) }
    let!(:status) { PostStatusService.new.call(account, text: 'Hello #foo') }

    it 'changes tags' do
      subject.call(status, status.account_id, text: 'Hello #bar')

      expect(status.tags.pluck(:name)).to eq %w(bar)
    end
  end

  it 'notifies ActivityPub about the update' do
    status = Fabricate(:status, text: 'Foo')
    allow(ActivityPub::DistributionWorker).to receive(:perform_async)
    subject.call(status, status.account_id, text: 'Bar')
    expect(ActivityPub::DistributionWorker).to have_received(:perform_async)
  end
end
