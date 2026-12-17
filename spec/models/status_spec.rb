# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Status do
  subject { Fabricate(:status, account: alice) }

  let(:alice) { Fabricate(:account, username: 'alice') }
  let(:bob)   { Fabricate(:account, username: 'bob') }
  let(:other) { Fabricate(:status, account: bob, text: 'Skulls for the skull god! The enemy\'s gates are sideways!') }

  describe 'persisted timestamps' do
    let(:timestamp) { Time.utc(2025, 1, 3, 5, 17, 43, 123_456) }

    it 'reads a PostgreSQL JSON timestamp as UTC without losing microseconds', :aggregate_failures do
      Time.use_zone('Pacific/Auckland') do
        status = described_class.instantiate(created_at: '2025-01-03T05:17:43.123456')

        expect(status.created_at).to eq(timestamp)
        expect(status.created_at).to be_utc
        expect(status.created_at.usec).to eq(123_456)
      end
    end

    it 'normalizes typed times and explicit offsets without mutating the input', :aggregate_failures do
      offset_time = timestamp.getlocal('+08:00')
      status = described_class.instantiate(created_at: offset_time, updated_at: '2025-01-03T13:17:43.123456+08:00')

      expect(status).to have_attributes(created_at: timestamp, updated_at: timestamp)
      expect(status.created_at).to be_utc
      expect(status.updated_at).to be_utc
      expect(offset_time.utc_offset).to eq(8.hours)
    end
  end

  describe '.find_many' do
    it 'loads distinct matching records in a single query' do
      ids = [subject.id, other.id, subject.id, -1]
      events = capture_notifications('sql.qsql') do
        expect(described_class.find_many(ids)).to contain_exactly(subject, other)
      end

      expect(events.map { |event| event.payload[:label] }).to eq(['StatusGraphQueries::FindStatuses'])
    end
  end

  describe 'federated post identity' do
    it 'projects only IDs for federation presence checks and import references', :aggregate_failures do
      remote = Fabricate(:remote_account)
      older, newer, discarded = Fabricate.times(3, :status, account: remote)
      discarded.discard!
      expect(Status).not_to receive(:instantiate)

      expect(Posting::FederatedUri.exists_for_author?(remote.id, older.uri)).to be(true)
      expect(Posting::FederatedUri.exists_for_author?(remote.id, discarded.uri)).to be(false)
      expect(Posting::FederatedUri.exists_for_author?(alice.id, older.uri)).to be(false)
      expect(Posting::FederatedUri.ids_for_uris([older.uri, nil, newer.uri, discarded.uri, older.uri])).to eq([newer.id, older.id])
    end

    it 'matches only the author and ignores discarded statuses', :aggregate_failures do
      remote = Fabricate(:remote_account)
      status = Fabricate(:status, account: remote)
      expect(Posting::FederatedUri.find_by_author(remote.id, status.uri)).to eq(status)
      expect(Posting::FederatedUri.find_by_author(alice.id, status.uri)).to be_nil

      StatusFixture.write_row(status, deleted_at: Time.current)
      expect(Posting::FederatedUri.find_by_author(remote.id, status.uri)).to be_nil
    end
  end

  describe '.find_for_account!' do
    it 'finds only kept statuses owned by the requested account', :aggregate_failures do
      expect(described_class.find_for_account!(alice.id, subject.id.to_s)).to eq(subject)
      expect { described_class.find_for_account!(bob.id, subject.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)

      StatusFixture.write_row(subject, deleted_at: Time.current)
      expect { described_class.find_for_account!(alice.id, subject.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(described_class.find_including_discarded!(subject.id)).to eq(subject)
    end
  end

  describe '.account_has_statuses?' do
    it 'ignores discarded statuses and statuses from another account', :aggregate_failures do
      expect(described_class.account_has_statuses?(subject.account_id)).to be(true)
      other
      StatusFixture.write_row(subject, deleted_at: Time.current)
      expect(described_class.account_has_statuses?(subject.account_id)).to be(false)
    end
  end

  describe '.purge_ids' do
    it 'purges only selected ids even when already discarded', :aggregate_failures do
      StatusFixture.write_row(subject, deleted_at: Time.current)
      unrelated = other

      expect(described_class.purge_ids([subject.id])).to eq(1)
      expect(described_class.find_including_discarded(subject.id)).to be_nil
      expect(described_class.find(unrelated.id)).to eq(unrelated)
    end
  end

  describe '#add_tag' do
    it 'persists one link without changing the tags on another status', :aggregate_failures do
      tag = Fabricate.build(:tag)
      expect(subject.tags).to be_empty
      subject.add_tag(tag)
      subject.add_tag(tag)

      expect(subject.tags).to eq([tag])
      expect(described_class.find(subject.id).tags).to eq([tag])
      expect(other.tags).to be_empty
    end
  end

  describe '#attach_media' do
    it 'keeps a loaded attachment list and the stored owner in sync', :aggregate_failures do
      media = Fabricate(:media_attachment, account: alice)
      expect(subject.media_attachments).to be_empty
      expect(subject.attach_media(media).status).to equal(subject)

      expect(subject.media_attachments).to eq([media])
      expect(described_class.find(subject.id).media_attachments).to eq([media])
      expect(media.reload.status_id).to eq(subject.id)
    end
  end

  describe '#build_mention' do
    it 'keeps drafts and inverse references without treating silent mentions as active', :aggregate_failures do
      status = Fabricate.build(:status, account: alice)
      silent = status.build_mention(account: bob, silent: true)

      expect(status.mentions).to eq([silent])
      expect(status.active_mentions).to be_empty
      expect(silent.status).to equal(status)
      expect(silent).not_to be_persisted

      status.save!
      expect(described_class.find(status.id).mentions).to eq([silent])
    end
  end

  describe '#edits' do
    it 'reads new revisions in order without including edits for another status', :aggregate_failures do
      first = Fabricate(:status_edit, status: subject, account: alice, text: 'First')
      expect(subject.edits).to eq([first])

      Fabricate(:status_edit, status: other, account: bob, text: 'Unrelated')
      second = Fabricate(:status_edit, status: subject, account: alice, text: 'Second')

      edits = subject.edits
      expect(edits).to eq([first, second])
      expect(edits.first.status).to equal(subject)
    end
  end

  describe 'writing a post row' do
    it 'updates only dirty columns from a stale status instance', :aggregate_failures do
      original = subject
      stale = described_class.find(original.id)
      original.spoiler_text = 'Other editor’s warning'
      Posting::Revision.commit!(original)

      expect(stale.changed?).to be(false)
      stale.text = 'Changed text'
      expect(stale.changed?).to be(true)
      Posting::Revision.commit!(stale)

      expect(stale).to have_attributes(text: 'Changed text', spoiler_text: 'Other editor’s warning', changed?: false)
      expect(original.reload).to have_attributes(text: 'Changed text', spoiler_text: 'Other editor’s warning')
    end

    it 'commits a revision inside the caller transaction without opening a nested write transaction', :aggregate_failures do
      subject.text = 'Joined revision'
      expect(Status).to receive(:write).once.and_call_original

      Status.write { |db, transaction| Posting::Revision.commit_in!(db, transaction, subject) }

      expect(subject.reload.text).to eq('Joined revision')
    end

    it 'does not relink hashtags removed after the post was read' do
      tag = Fabricate(:tag)
      subject.tags = [tag]
      described_class.find(subject.id).tags = []

      subject.text = 'Revision without the removed hashtag'
      Posting::Revision.commit!(subject)

      expect(subject.reload.tags).to be_empty
    end

    it 'cannot edit a post that changed hands or was discarded after lookup', :aggregate_failures do
      stale = described_class.find(subject.id)
      StatusFixture.write_row(subject, account_id: bob.id)
      stale.text = 'Stale edit'
      expect { Posting::Revision.commit!(stale) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(subject.reload.text).not_to eq('Stale edit')

      stale = described_class.find(other.id)
      other.discard!
      stale.text = 'Too late'
      expect { Posting::Revision.commit!(stale) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(other.reload.text).not_to eq('Too late')
    end

    it 'cannot redirect an edit by assigning another post ID' do
      original_text = other.text
      subject.id = other.id
      subject.text = 'Wrong row'

      expect { Posting::Revision.commit!(subject) }.to raise_error(ArgumentError)
      expect(other.reload.text).to eq(original_text)
    end

    it 'refuses to lock a different post even by the same author' do
      target = Fabricate(:status, account: alice)
      subject.id = target.id
      expect { Posting::Edit.call(subject, editor_id: alice.id, options: { text: 'Wrong post' }) }
        .to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(target.reload.text).not_to eq('Wrong post')
    end

    it 'does not remove a transferred post on behalf of the old author' do
      stale = described_class.find(subject.id)
      StatusFixture.write_row(subject, account_id: bob.id)
      expect { stale.discard }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect { stale.destroy }.to raise_error(Mastodon::Persistence::RecordNotFound)
      stale.delete
      expect(subject.reload).to be_kept
    end

    it 'silently drops only the original row, even with a synthetic response ID' do
      original = subject.id
      subject.id = other.id
      subject.delete
      expect(described_class.find_by(id: original)).to be_nil
      expect(other.reload).to be_kept
    end

    it 'does not overwrite the winning reply parent after a late fetch' do
      stale = described_class.find(subject.id)
      winner = Fabricate(:status)
      expect(Posting::ReplyParent.resolve!(subject, winner)).to be(true)
      expect(Posting::ReplyParent.resolve!(stale, other)).to be(false)
      expect(subject.reload.in_reply_to_id).to eq(winner.id)
    end

    it 'distinguishes a cleared nullable field from an omitted field', :aggregate_failures do
      post = Fabricate(:status, language: 'en', edited_at: 1.hour.ago, sensitive: true, ordered_media_attachment_ids: [11, 12])
      stale = described_class.find(post.id)
      post.ordered_media_attachment_ids = [12, 11]
      Posting::Revision.commit!(post)
      stale.edited_at = nil
      stale.language = nil
      stale.sensitive = false
      Posting::Revision.commit!(stale)

      expect(stale).to have_attributes(language: nil, edited_at: nil, sensitive: false, ordered_media_attachment_ids: [12, 11])
      expect(post.reload).to have_attributes(language: nil, edited_at: nil, sensitive: false, ordered_media_attachment_ids: [12, 11])
    end

    it 'drops both poll caches when a concurrent edit detaches the poll' do
      post = Fabricate(:status, account: alice, poll_attributes: { options: %w(Yes No), expires_at: 1.day.from_now })
      stale = described_class.find(post.id)
      expect(stale.poll).to be_present
      Posting::Edit.call(post, editor_id: alice.id, options: { poll: nil })
      stale.text = 'Just text now'
      Posting::Revision.commit!(stale)
      expect(stale.poll_id).to be_nil
      expect(stale.preloadable_poll).to be_nil
      expect(stale.poll).to be_nil
    end

    it 'rejects raw updates to non-writable fields without a statement' do
      original = subject
      expect(Posting::Queries::ReviseContent).not_to receive(:call)
      original.created_at = 1.day.ago
      expect { Posting::Revision.commit!(original) }.to raise_error(ArgumentError, /created_at/)
    end
  end

  describe '#local?' do
    it 'returns true when no remote URI is set' do
      expect(subject.local?).to be true
    end

    it 'returns false if a remote URI is set' do
      alice.update(domain: 'example.com')
      Posting::Revision.commit!(subject)
      expect(subject.local?).to be false
    end

    it 'returns true if a URI is set and `local` is true' do
      StatusFixture.write_row(subject, uri: 'example.com')
      expect(subject.local?).to be true
    end
  end

  describe 'discarding a post and its boosts' do
    it 'refreshes only boosts that were kept or shared the previous discard time', :aggregate_failures do
      original = subject
      shared = Fabricate(:status, reblog: original)
      independent = Fabricate(:status, reblog: original)
      start = Time.current.change(usec: 123_456)

      travel_to(start, with_usec: true) { Posting::Discard.call(independent) }
      first_discard = start + 1.second
      travel_to(first_discard, with_usec: true) { Posting::Discard.call(original) }

      second_discard = first_discard + 1.second
      travel_to(second_discard, with_usec: true) do
        expect(Posting::Discard.call(original)).to be(false)
        expect(Posting::Discard.call(original, include_already_discarded: true)).to be(true)
      end

      expect(original).to have_attributes(deleted_at: second_discard, updated_at: second_discard, changed?: false)
      expect(shared.reload.deleted_at).to eq(second_discard)
      expect(independent.reload.deleted_at).to eq(start)
    end
  end

  describe '#reblog?' do
    it 'returns true when the status reblogs another status' do
      subject.reblog = other
      expect(subject.reblog?).to be true
    end

    it 'returns false if the status is self-contained' do
      expect(subject.reblog?).to be false
    end
  end

  describe '#reply?' do
    it 'returns true if the status references another' do
      subject.thread = other
      expect(subject.reply?).to be true
    end

    it 'returns false if the status is self-contained' do
      expect(subject.reply?).to be false
    end
  end

  describe 'destroying a complete post graph' do
    it 'rolls back the post, dependent interactions, and counters on a late failure', :clean_committed_records, use_transactional_tests: false, aggregate_failures: true do
      favourite = Fabricate(:favourite, status: subject)
      bookmark = Fabricate(:bookmark, status: subject)
      author = subject.account
      author_count = author.reload.statuses_count
      allow(Posting::Queries::DecrementAuthorStatusCount).to receive(:call).with(anything, account_id: author.id).and_wrap_original do |decrement, db, **binds|
        decrement.call(db, **binds)
        raise 'failed after status and dependent deletion'
      end

      expect { Posting::Destroy.call(subject) }.to raise_error('failed after status and dependent deletion')
      expect(subject).not_to be_destroyed
      expect(described_class.find(subject.id)).to eq(subject)
      expect(FavouriteRepository.fetch_entry(favourite.id)).to be_present
      expect(BookmarkRepository.find(account_id: bookmark.account_id, status_id: subject.id)).to be_present
      expect(subject.reload.favourites_count).to eq(1)
      expect(author.reload.statuses_count).to eq(author_count)
    end
  end

  describe '#verb' do
    context 'when destroyed?' do
      it 'returns :delete' do
        subject.destroy
        expect(subject.verb).to be :delete
      end
    end

    context 'when not destroyed?' do
      context 'when reblog?' do
        it 'returns :share' do
          subject.reblog = other
          expect(subject.verb).to be :share
        end
      end

      context 'when not reblog?' do
        it 'returns :post' do
          subject.reblog = nil
          expect(subject.verb).to be :post
        end
      end
    end
  end

  describe '#object_type' do
    it 'is note when the status is self-contained' do
      expect(subject.object_type).to be :note
    end

    it 'is comment when the status replies to another' do
      subject.thread = other
      expect(subject.object_type).to be :comment
    end
  end

  describe '#content' do
    it 'returns the text of the status if it is not a reblog' do
      expect(subject.content).to eql subject.text
    end

    it 'returns the text of the reblogged status' do
      subject.reblog = other
      expect(subject.content).to eql other.text
    end
  end

  describe '#target' do
    it 'returns nil if the status is self-contained' do
      expect(subject.target).to be_nil
    end

    it 'returns nil if the status is a reply' do
      subject.thread = other
      expect(subject.target).to be_nil
    end

    it 'returns the reblogged status' do
      subject.reblog = other
      expect(subject.target).to eq other
    end
  end

  describe '#reblogs_count' do
    it 'is the number of reblogs' do
      Fabricate(:status, account: bob, reblog: subject)
      Fabricate(:status, account: alice, reblog: subject)

      expect(subject.reblogs_count).to eq 2
    end

    it 'is decremented when reblog is removed' do
      reblog = Fabricate(:status, account: bob, reblog: subject)
      expect(subject.reblogs_count).to eq 1
      reblog.destroy
      expect(subject.reblogs_count).to eq 0
    end

    it 'does not fail when original is deleted before reblog' do
      reblog = Fabricate(:status, account: bob, reblog: subject)
      expect(subject.reblogs_count).to eq 1
      expect { subject.destroy }.to_not raise_error
      expect(described_class.find_by(id: reblog.id)).to be_nil
    end
  end

  describe '#untrusted_reblogs_count' do
    before do
      alice.update(domain: 'example.com')
      subject.status_stat.tap do |status_stat|
        status_stat.untrusted_reblogs_count = 0
        StatusFixture.counts(status_stat)
      end
      Posting::Revision.commit!(subject)
    end

    it 'is incremented by the number of reblogs' do
      Fabricate(:status, account: bob, reblog: subject)
      Fabricate(:status, account: alice, reblog: subject)

      expect(subject.untrusted_reblogs_count).to eq 2
    end

    it 'is decremented when reblog is removed' do
      reblog = Fabricate(:status, account: bob, reblog: subject)
      expect(subject.untrusted_reblogs_count).to eq 1
      reblog.destroy
      expect(subject.untrusted_reblogs_count).to eq 0
    end
  end

  describe '#replies_count' do
    it 'is the number of replies' do
      Fabricate(:status, account: bob, thread: subject)
      expect(subject.replies_count).to eq 1
    end

    it 'is decremented when reply is removed' do
      reply = Fabricate(:status, account: bob, thread: subject)
      expect(subject.replies_count).to eq 1
      reply.destroy
      expect(subject.replies_count).to eq 0
    end
  end

  describe '#favourites_count' do
    it 'is the number of favorites' do
      Fabricate(:favourite, account: bob, status: subject)
      Fabricate(:favourite, account: alice, status: subject)

      expect(subject.favourites_count).to eq 2
    end

    it 'is decremented when favourite is removed' do
      favourite = Fabricate(:favourite, account: bob, status: subject)
      expect(subject.favourites_count).to eq 1
      FavouriteRepository.destroy(favourite)
      expect(subject.favourites_count).to eq 0
    end
  end

  describe '#in_reply_to_account' do
    let(:account) { Fabricate :account }
    let!(:status_from_account) { Fabricate :status, account: account }
    let!(:reply_to_account_status) { Fabricate :status, thread: status_from_account }
    let!(:reply_to_other) { Fabricate :status, thread: Fabricate(:status) }

    it 'distinguishes replies by the account they reply to', :aggregate_failures do
      expect(reply_to_account_status.in_reply_to_account).to eq(account)
      expect(reply_to_other.in_reply_to_account).not_to eq(account)
    end
  end

  describe '#untrusted_favourites_count' do
    before do
      alice.update(domain: 'example.com')
      subject.status_stat.tap do |status_stat|
        status_stat.untrusted_favourites_count = 0
        StatusFixture.counts(status_stat)
      end
      Posting::Revision.commit!(subject)
    end

    it 'is incremented by favorites' do
      Fabricate(:favourite, account: bob, status: subject)
      Fabricate(:favourite, account: alice, status: subject)

      expect(subject.untrusted_favourites_count).to eq 2
    end

    it 'is decremented when favourite is removed' do
      favourite = Fabricate(:favourite, account: bob, status: subject)
      expect(subject.untrusted_favourites_count).to eq 1
      FavouriteRepository.destroy(favourite)
      expect(subject.untrusted_favourites_count).to eq 0
    end
  end

  describe '#proper' do
    it 'is itself for original statuses' do
      expect(subject.proper).to eq subject
    end

    it 'is the source status for reblogs' do
      subject.reblog = other
      expect(subject.proper).to eq other
    end
  end

  describe '#reported?' do
    context 'when the status is not reported' do
      it 'does not match evidence for a different author and uses one query', :aggregate_failures do
        status = subject
        other = Fabricate(:account)
        Fabricate(:report, target_account: other, status_ids: [status.id])
        Fabricate(:account_warning, target_account: other, status_ids: [status.id])

        events = capture_notifications('sql.qsql') { expect(status.reported?).to be false }
        expect(events.map { |event| event.payload[:label] }).to eq(['ReportQueries::HasRetainedStatusEvidence'])
      end
    end

    context 'when the status is part of an open report' do
      before do
        Fabricate(:report, target_account: subject.account, status_ids: [subject.id])
      end

      it 'returns true' do
        expect(subject.reported?).to be true
      end
    end

    context 'when the status is part of a closed report with an account warning mentioning the account' do
      before do
        report = Fabricate(:report, target_account: subject.account, status_ids: [subject.id])
        report.resolve!(Fabricate(:account))
        Fabricate(:account_warning, target_account: subject.account, status_ids: [subject.id], report: report)
      end

      it 'returns true' do
        expect(subject.reported?).to be true
      end
    end

    context 'when the status is part of a closed report with an account warning not mentioning the account' do
      before do
        report = Fabricate(:report, target_account: subject.account, status_ids: [subject.id])
        report.resolve!(Fabricate(:account))
        Fabricate(:account_warning, target_account: subject.account, report: report)
      end

      it 'returns false' do
        expect(subject.reported?).to be false
      end
    end
  end

  describe '#ordered_media_attachments' do
    let(:status) { Fabricate(:status) }

    let(:first_attachment) { Fabricate(:media_attachment) }
    let(:second_attachment) { Fabricate(:media_attachment) }
    let(:last_attachment) { Fabricate(:media_attachment) }
    let(:extra_attachment) { Fabricate(:media_attachment) }

    before do
      stub_const('Status::MEDIA_ATTACHMENTS_LIMIT', 3)

      # Add attachments out of order
      status.attach_media(second_attachment)
      status.attach_media(last_attachment)
      status.attach_media(extra_attachment)
      status.attach_media(first_attachment)
    end

    context 'when ordered_media_attachment_ids is not set' do
      it 'returns up to MEDIA_ATTACHMENTS_LIMIT attachments' do
        expect(status.ordered_media_attachments.size).to eq Status::MEDIA_ATTACHMENTS_LIMIT
      end
    end

    context 'when ordered_media_attachment_ids is set' do
      before do
        status.ordered_media_attachment_ids = [first_attachment.id, second_attachment.id, last_attachment.id, extra_attachment.id]
        Posting::Revision.commit!(status)
      end

      it 'returns up to MEDIA_ATTACHMENTS_LIMIT attachments in the expected order' do
        expect(status.ordered_media_attachments).to eq [first_attachment, second_attachment, last_attachment]
      end
    end
  end

  describe '#reblogs' do
    let!(:original) { Fabricate(:status) }
    let!(:reblog) { Fabricate(:status, reblog: original) }

    it 'returns only kept boosts of the status', :aggregate_failures do
      Fabricate(:status, reblog: Fabricate(:status))
      discarded = Fabricate(:status, reblog: original)
      StatusFixture.write_row(discarded, deleted_at: Time.current)

      expect(original.reblogs).to contain_exactly(reblog)
      expect(reblog.reblogs).to be_empty
    end
  end

  describe '#with_poll?' do
    let!(:poll_status) { Fabricate(:status, poll: Fabricate(:poll)) }
    let!(:no_poll_status) { Fabricate(:status) }

    it 'identifies the statuses with a poll' do
      expect([poll_status, no_poll_status].select(&:with_poll?)).to eq([poll_status])
    end

    it 'identifies the statuses without a poll' do
      expect([poll_status, no_poll_status].reject(&:with_poll?)).to eq([no_poll_status])
    end
  end

  describe 'Tag feed matches on any tag' do
    let(:tag_cats) { Fabricate(:tag, name: 'cats') }
    let(:tag_dogs) { Fabricate(:tag, name: 'dogs') }
    let(:tag_zebras) { Fabricate(:tag, name: 'zebras') }
    let!(:status_with_tag_cats) { Fabricate(:status, tags: [tag_cats]) }
    let!(:status_with_tag_dogs) { Fabricate(:status, tags: [tag_dogs]) }
    let!(:status_tagged_with_zebras) { Fabricate(:status, tags: [tag_zebras]) }
    let!(:status_without_tags) { Fabricate(:status, tags: []) }
    let!(:status_with_all_tags) { Fabricate(:status, tags: [tag_cats, tag_dogs, tag_zebras]) }

    context 'when given one tag' do
      it 'returns the expected statuses' do
        expect(TagFeed.new(tag_cats, nil).get(20))
          .to include(status_with_tag_cats, status_with_all_tags)
          .and not_include(status_without_tags)
        expect(TagFeed.new(tag_dogs, nil).get(20))
          .to include(status_with_tag_dogs, status_with_all_tags)
          .and not_include(status_without_tags)
        expect(TagFeed.new(tag_zebras, nil).get(20))
          .to include(status_tagged_with_zebras, status_with_all_tags)
          .and not_include(status_without_tags)
      end
    end

    context 'when given multiple tags' do
      it 'returns the expected statuses' do
        expect(TagFeed.new(tag_cats, nil, any: [tag_dogs.name]).get(20))
          .to include(status_with_tag_cats, status_with_tag_dogs, status_with_all_tags)
          .and not_include(status_without_tags)
        expect(TagFeed.new(tag_cats, nil, any: [tag_zebras.name]).get(20))
          .to include(status_with_tag_cats, status_tagged_with_zebras, status_with_all_tags)
          .and not_include(status_without_tags)
        expect(TagFeed.new(tag_dogs, nil, any: [tag_zebras.name]).get(20))
          .to include(status_with_tag_dogs, status_tagged_with_zebras, status_with_all_tags)
          .and not_include(status_without_tags)
      end
    end
  end

  describe 'Tag feed matches on all tags' do
    let(:tag_cats) { Fabricate(:tag, name: 'cats') }
    let(:tag_dogs) { Fabricate(:tag, name: 'dogs') }
    let(:tag_zebras) { Fabricate(:tag, name: 'zebras') }
    let!(:status_with_tag_cats) { Fabricate(:status, tags: [tag_cats]) }
    let!(:status_with_tag_dogs) { Fabricate(:status, tags: [tag_dogs]) }
    let!(:status_tagged_with_zebras) { Fabricate(:status, tags: [tag_zebras]) }
    let!(:status_without_tags) { Fabricate(:status, tags: []) }
    let!(:status_with_all_tags) { Fabricate(:status, tags: [tag_cats, tag_dogs]) }

    context 'when given one tag' do
      it 'returns the expected statuses' do
        expect(TagFeed.new(tag_cats, nil).get(20))
          .to include(status_with_tag_cats, status_with_all_tags)
          .and not_include(status_without_tags)
        expect(TagFeed.new(tag_dogs, nil).get(20))
          .to include(status_with_tag_dogs, status_with_all_tags)
          .and not_include(status_without_tags)
        expect(TagFeed.new(tag_zebras, nil).get(20))
          .to include(status_tagged_with_zebras)
          .and not_include(status_without_tags)
      end
    end

    context 'when given multiple tags' do
      it 'returns the expected statuses' do
        expect(TagFeed.new(tag_cats, nil, all: [tag_dogs.name]).get(20))
          .to include(status_with_all_tags)
        expect(TagFeed.new(tag_cats, nil, all: [tag_zebras.name]).get(20))
          .to eq []
        expect(TagFeed.new(tag_dogs, nil, all: [tag_zebras.name]).get(20))
          .to eq []
      end
    end
  end

  describe 'Tag feed excludes matching tags' do
    let(:candidate_tag) { Fabricate(:tag, name: 'candidates') }
    let(:tag_cats) { Fabricate(:tag, name: 'cats') }
    let(:tag_dogs) { Fabricate(:tag, name: 'dogs') }
    let(:tag_zebras) { Fabricate(:tag, name: 'zebras') }
    let!(:status_with_tag_cats) { Fabricate(:status, tags: [candidate_tag, tag_cats]) }
    let!(:status_with_tag_dogs) { Fabricate(:status, tags: [candidate_tag, tag_dogs]) }
    let!(:status_tagged_with_zebras) { Fabricate(:status, tags: [candidate_tag, tag_zebras]) }
    let!(:status_without_excluded_tags) { Fabricate(:status, tags: [candidate_tag]) }
    let!(:status_with_all_tags) { Fabricate(:status, tags: [candidate_tag, tag_cats, tag_dogs, tag_zebras]) }

    context 'when given one tag' do
      it 'returns the expected statuses' do
        expect(TagFeed.new(candidate_tag, nil, none: [tag_cats.name]).get(20))
          .to include(status_with_tag_dogs, status_tagged_with_zebras, status_without_excluded_tags)
          .and not_include(status_with_all_tags)
        expect(TagFeed.new(candidate_tag, nil, none: [tag_dogs.name]).get(20))
          .to include(status_with_tag_cats, status_tagged_with_zebras, status_without_excluded_tags)
          .and not_include(status_with_all_tags)
        expect(TagFeed.new(candidate_tag, nil, none: [tag_zebras.name]).get(20))
          .to include(status_with_tag_cats, status_with_tag_dogs, status_without_excluded_tags)
          .and not_include(status_with_all_tags)
      end
    end

    context 'when given multiple tags' do
      it 'returns the expected statuses' do
        expect(TagFeed.new(candidate_tag, nil, none: [tag_cats.name, tag_dogs.name]).get(20))
          .to include(status_tagged_with_zebras, status_without_excluded_tags)
          .and not_include(status_with_all_tags)
        expect(TagFeed.new(candidate_tag, nil, none: [tag_cats.name, tag_zebras.name]).get(20))
          .to include(status_with_tag_dogs, status_without_excluded_tags)
          .and not_include(status_with_all_tags)
        expect(TagFeed.new(candidate_tag, nil, none: [tag_dogs.name, tag_zebras.name]).get(20))
          .to include(status_with_tag_cats, status_without_excluded_tags)
          .and not_include(status_with_all_tags)
      end
    end
  end

  describe 'Validations' do
    context 'with a remote account' do
      subject { Fabricate.build :status, account: remote_account }

      let(:remote_account) { Fabricate :account, domain: 'example.com' }

      it { is_expected.to_not allow_value('').for(:uri) }

      it 'rejects another kept post with the same URI without loading its row', :aggregate_failures do
        existing = Fabricate(:status, account: remote_account, uri: 'https://example.com/statuses/same')
        subject.uri = existing.uri
        expect(Posting::Queries::KeptStatusByUri).not_to receive(:call)

        expect(subject).not_to be_valid
        expect(subject.errors.details[:uri]).to include(error: :taken)
        expect(existing).to be_valid

        existing.discard!
        expect(subject).to be_valid
      end
    end
  end

  describe 'Callbacks' do
    describe 'Stripping content when required' do
      context 'with a remote account' do
        subject { Fabricate.build :status, local: false, account:, text: '   text   ', spoiler_text: '   spoiler   ' }

        let(:account) { Fabricate.build :account, domain: 'host.example' }

        it 'preserves content' do
          expect { subject.valid? }
            .to not_change(subject, :text)
            .and not_change(subject, :spoiler_text)
        end
      end

      context 'with a local account' do
        let(:account) { Fabricate.build :account, domain: nil }

        context 'with populated fields' do
          subject { Fabricate.build :status, local: true, account:, text: '   text   ', spoiler_text: '   spoiler   ' }

          it 'strips content' do
            expect { subject.valid? }
              .to change(subject, :text).to('text')
              .and change(subject, :spoiler_text).to('spoiler')
          end
        end

        context 'with empty fields' do
          subject { Fabricate.build :status, local: true, account:, text: nil, spoiler_text: nil }

          it 'preserves content' do
            expect { subject.valid? }
              .to not_change(subject, :text)
              .and not_change(subject, :spoiler_text)
          end
        end
      end
    end

    describe 'Wiring up replies and conversations' do
      it 'sets account being replied to correctly over intermediary nodes' do
        first_status = Fabricate(:status, account: bob)
        intermediary = Fabricate(:status, thread: first_status, account: alice)
        final        = Fabricate(:status, thread: intermediary, account: alice)

        expect(final.in_reply_to_account_id).to eq bob.id
      end

      it 'uses the supplied draft conversation rather than inserting a second root' do
        root = Conversation.new(uri: 'https://example.org/conversation/1')
        post = described_class.new(account: alice, conversation: root, text: 'First')
        expect { post.save! }.to change(Conversation, :count).by(1)
        expect(post.conversation).to equal(root)
        expect(root.reload.parent_status_id).to eq(post.id)
      end

      it 'does not keep a provisional conversation when a draft becomes a reply' do
        parent = Fabricate(:status)
        post = described_class.new(account: alice, text: 'Actually a reply')
        expect(post).to be_valid
        post.thread = parent
        expect { post.save! }.not_to change(Conversation, :count)
        expect(post.conversation_id).to eq(parent.conversation_id)
      end

      it 'creates new conversation for stand-alone status' do
        new_status = nil
        expect do
          new_status = described_class.new(account: alice, text: 'First').tap(&:save!)
        end.to change(Conversation, :count).by(1)

        expect(new_status.conversation_id).to_not be_nil
        expect(new_status.conversation.parent_status_id).to eq new_status.id
      end

      it 'keeps conversation of parent node' do
        parent = Fabricate(:status, text: 'First')
        expect(described_class.new(account: alice, thread: parent, text: 'Response').tap(&:save!).conversation_id).to eq parent.conversation_id
      end

      it 'joins the original conversation when replying to a boost', :aggregate_failures do
        original = Fabricate(:status, account: bob)
        boost = ReblogService.new.call(alice, original)
        reply = described_class.new(account: alice, thread: boost, text: 'Reply to the original').tap(&:save!)

        expect(reply.reload).to have_attributes(in_reply_to_id: original.id, in_reply_to_account_id: bob.id,
                                                conversation_id: original.conversation_id, reply: true)
      end
    end

    describe 'Setting the `local` flag correctly' do
      it 'sets `local` to true for status by local account' do
        expect(described_class.new(account: alice, text: 'foo').tap(&:save!).local).to be true
      end

      it 'sets `local` to false for status by remote account' do
        alice.update(domain: 'example.com')
        expect(described_class.new(account: alice, text: 'foo').tap(&:save!).local).to be false
      end
    end

    describe 'after_create' do
      it 'saves ActivityPub uri as uri for local status' do
        status = described_class.new(account: alice, text: 'foo').tap(&:save!)
        status.reload
        expect(status.uri).to start_with('https://')
      end
    end
  end
end
