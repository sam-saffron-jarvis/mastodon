# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountMerge::Consolidate do
  let!(:account) { Fabricate(:account) }

  describe '.duplicates_of' do
    it 'excludes the survivor before hydrating candidate accounts' do
      survivor = Fabricate(:remote_account)
      allow(Account).to receive(:instantiate).and_call_original

      expect(described_class.duplicates_of(survivor)).to be_empty
      expect(Account).not_to have_received(:instantiate)
    end
  end

  describe '.call' do
    it 'never removes the source when reattribution raises' do
      duplicate = Fabricate(:remote_account)
      allow(AccountMerge::Transfer).to receive(:call).with(from_id: duplicate.id, into: account.id).and_raise('transfer interrupted')
      allow(AccountLifecycle::Remove).to receive(:call).and_call_original

      expect { described_class.call(from: duplicate, into: account) }.to raise_error('transfer interrupted')

      expect(AccountLifecycle::Remove).not_to have_received(:call).with(duplicate)
      expect(Account.find(duplicate.id)).to eq(duplicate)
    end
  end

  describe '.reattribute!' do
    let(:other_account) { Fabricate(:account) }
    let!(:status) { Fabricate(:status, account: other_account) }
    let!(:follow) { Fabricate(:follow, account: other_account) }
    let!(:reverse_follow) { Fabricate(:follow, target_account: other_account) }

    it 'transfers a recommendation suppression to the surviving account' do
      suppression = FollowRecommendationSuppression.create!(account: other_account)
      expect { AccountMerge::Consolidate.reattribute!(from: other_account, into: account) }.to change { suppression.reload.account_id }.from(other_account.id).to(account.id)
    end

    it 'keeps the surviving suppression and continues merging after a uniqueness conflict' do
      existing = FollowRecommendationSuppression.create!(account: account)
      FollowRecommendationSuppression.create!(account: other_account)
      expect { AccountMerge::Consolidate.reattribute!(from: other_account, into: account) }.to change { reverse_follow.reload.target_account_id }.to(account.id)
      expect(account.follow_recommendation_suppression).to eq(existing)
    end

    it 'reattributes records' do
      expect { AccountMerge::Consolidate.reattribute!(from: other_account, into: account) }
        .to change { status.reload.account_id }.to(account.id)
        .and change { follow.reload.account_id }.to(account.id)
        .and change { reverse_follow.reload.target_account_id }.to(account.id)
    end

    it 'transfers only tombstones owned by the merged account, preserving their deletion evidence', :aggregate_failures do
      uri = 'https://elsewhere.example/objects/1'
      ordinary = Fabricate(:tombstone, account: other_account, uri: uri)
      moderated = Fabricate(:tombstone, account: other_account, uri: uri, by_moderator: true)
      unrelated = Fabricate(:tombstone, uri: uri)
      unrelated_owner = unrelated.account_id

      AccountMerge::Consolidate.reattribute!(from: other_account, into: account)

      expect(ordinary.reload).to have_attributes(account_id: account.id, uri: uri, by_moderator: nil)
      expect(moderated.reload).to have_attributes(account_id: account.id, uri: uri, by_moderator: true)
      expect(unrelated.reload).to have_attributes(account_id: unrelated_owner, uri: uri)
    end

    it 'transfers filed reports but keeps unrelated reporters and target evidence intact' do
      sent = Fabricate(:report, account: other_account, status_ids: [status.id])
      received = Fabricate(:report, target_account: other_account)
      original_reporter = received.account_id

      AccountMerge::Consolidate.reattribute!(from: other_account, into: account)

      expect(sent.reload).to have_attributes(account_id: account.id, status_ids: [status.id])
      expect(received.reload).to have_attributes(account_id: original_reporter, target_account_id: other_account.id)
    end

    it 'moves the reporter without replaying an old assignment, resolution or evidence set' do
      target = Fabricate(:account)
      report = Fabricate(:report, account: other_account, target_account: target)
      reviewer = Fabricate(:account)
      evidence = Fabricate(:status, account: target)
      allow(Report).to receive(:each_filed_by).with(other_account.id).and_wrap_original do |find, id|
        snapshots = []
        find.call(id) { |snapshot| snapshots << snapshot }
        report.assign_to_self!(reviewer)
        report.add_status_evidence!([evidence.id])
        report.resolve!(reviewer)
        snapshots
      end

      AccountMerge::Consolidate.reattribute!(from: other_account, into: account)

      expect(report.reload).to have_attributes(account_id: account.id, assigned_account_id: reviewer.id,
                                               action_taken_by_account_id: reviewer.id, status_ids: [evidence.id])
    end

    it 'leaves posts moved or discarded between the account scan and transfer alone', :aggregate_failures do
      moved = Fabricate(:status, account: other_account)
      survivor = Fabricate(:account)
      allow(AccountMerge::Queries::PostIds).to receive(:call).and_wrap_original do |scan, db, **binds|
        ids = scan.call(db, **binds)
        moved.account_id = survivor.id
        moved.save!(validate: false)
        status.discard!
        ids
      end

      AccountMerge::Consolidate.reattribute!(from: other_account, into: account)

      expect(moved.reload.account_id).to eq(survivor.id)
      expect(status.reload.account_id).to eq(other_account.id)
      expect(status).to be_discarded
    end

    it 'preserves silent recipients, skips collisions and rejects a stale edit after transfer', :aggregate_failures do
      post = Fabricate(:status)
      stale = Fabricate(:mention, account: other_account, status: post, silent: true)
      shared = Fabricate(:status)
      duplicate = Fabricate(:mention, account: other_account, status: shared)
      kept = Fabricate(:mention, account: account, status: shared, silent: true)

      AccountMerge::Consolidate.reattribute!(from: other_account, into: account)

      stale.destroy
      expect(stale).not_to be_destroyed
      stale.silent = false
      expect(stale.save).to be(false)
      expect(stale.reload).to have_attributes(account_id: account.id, status_id: post.id, silent: true)
      expect(duplicate.reload.account_id).to eq(other_account.id)
      expect(kept.reload).to have_attributes(account_id: account.id, silent: true)
    end

    it 'does not silence a recipient transferred since the text scan' do
      post = Fabricate(:status)
      previous = Fabricate(:mention, account: other_account, status: post)
      AccountMerge::Consolidate.reattribute!(from: other_account, into: account)

      Posting::Mentions.reconcile_scan(post, previous: [previous], current: [])

      expect(previous.reload).to have_attributes(account_id: account.id, silent: false)
    end

    it 'moves only kept statuses and reassigns owned polls and mentions', :aggregate_failures do
      discarded = Fabricate(:status, account: other_account)
      StatusFixture.write_row(discarded, deleted_at: Time.current)
      poll = Fabricate(:poll, account: other_account, status: status)
      foreign_status = Fabricate(:status)
      mention = Fabricate(:mention, account: other_account, status: foreign_status)
      unrelated = Fabricate(:mention, account: Fabricate(:account), status: foreign_status)
      unrelated_owner = unrelated.account_id

      AccountMerge::Consolidate.reattribute!(from: other_account, into: account)

      expect(status.reload.account_id).to eq(account.id)
      expect(discarded.reload.account_id).to eq(other_account.id)
      expect(poll.reload.account_id).to eq(account.id)
      expect(mention.reload.account_id).to eq(account.id)
      expect(unrelated.reload.account_id).to eq(unrelated_owner)
    end

    it 'does not transfer a notification permission already moved by another merge' do
      recipient = Fabricate(:account)
      current = Fabricate(:account)
      permission = NotificationPermission.grant!(account_id: recipient.id, from_account_id: other_account.id)
      stale = NotificationPermission.each_sent_by(other_account.id).find { |item| item.id == permission.id }
      NotificationPermission.reassign_sender!(permission, current.id)

      expect(NotificationPermission.reassign_sender!(stale, account.id)).to be_nil

      expect(NotificationPermission.find(permission.id).from_account_id).to eq(current.id)
      expect(NotificationPermission.find(stale.id).from_account_id).to eq(current.id)
      expect(NotificationPermission.allowed?(recipient.id, account.id)).to be(false)
    end

    it 'moves notification sender links and recomputes the request after skipping a conflict', :aggregate_failures do
      recipient = Fabricate(:account)
      mention = Fabricate(:mention, account: recipient, status:)
      notice = Fabricate(:notification, account: recipient, activity: mention, type: :mention, filtered: true)
      permission = NotificationPermission.grant!(account_id: recipient.id, from_account_id: other_account.id)
      request = Fabricate(:notification_request, account: recipient, from_account: other_account, last_status: status)
      unrelated = Fabricate(:notification)
      conflict_owner = Fabricate(:account)
      existing = Fabricate(:notification_request, account: conflict_owner, from_account: account)
      conflict = Fabricate(:notification_request, account: conflict_owner, from_account: other_account)
      # The conflicting newer row is visited first. The next batch still moves.
      stub_const('NotificationRequests::CLEANUP_BATCH_SIZE', 1)

      AccountMerge::Consolidate.reattribute!(from: other_account, into: account)

      expect(Notifications.find(notice.id)).to have_attributes(account_id: recipient.id, from_account_id: account.id)
      expect(NotificationPermission.find(permission.id)).to have_attributes(account_id: recipient.id, from_account_id: account.id)
      expect(NotificationRequests.find(request.id)).to have_attributes(account_id: recipient.id, from_account_id: account.id, notifications_count: 1)
      expect(Notifications.find(unrelated.id).from_account_id).to eq(unrelated.activity.account_id)
      expect(NotificationRequests.find(existing.id).from_account_id).to eq(account.id)
      expect(NotificationRequests.find(conflict.id).from_account_id).to eq(other_account.id)
    end

    it 'moves both sides of a quote without replaying acceptance or changing the activity', :aggregate_failures do
      target = Fabricate(:status)
      outgoing = Quote.new(status:, quoted_status: target, state: :accepted).tap(&:save!)
      incoming = Quote.new(status: Fabricate(:status), quoted_status: status, state: :pending).tap(&:save!)
      unrelated = Fabricate(:quote)
      original = unrelated.attributes
      activity = outgoing.activity_uri
      count = target.reload.quotes_count

      AccountMerge::Consolidate.reattribute!(from: other_account, into: account)

      expect(outgoing.reload).to have_attributes(account_id: account.id, quoted_account_id: target.account_id, activity_uri: activity, state: 'accepted')
      expect(incoming.reload).to have_attributes(quoted_account_id: account.id, state: 'pending')
      expect(target.reload.quotes_count).to eq(count)
      expect(unrelated.reload.attributes).to eq(original)
    end

    it 'reattributes hashtag follows, skipping a tag both accounts already follow' do
      shared_tag = Fabricate(:tag)
      only_other = Fabricate(:tag)
      create_tag_follow(account:, tag: shared_tag)
      create_tag_follow(account: other_account, tag: shared_tag)
      create_tag_follow(account: other_account, tag: only_other)

      AccountMerge::Consolidate.reattribute!(from: other_account, into: account)

      expect(TagFollows.tag_ids_for(account)).to contain_exactly(shared_tag.id, only_other.id)
      # Stock skipped the conflicting row instead of deleting it; the other
      # account's record is removed later with the account itself.
      expect(TagFollows.tag_ids_for(other_account)).to eq([shared_tag.id])
    end
  end

  it 'reattributes notes on both sides without overwriting notes on the surviving account' do
    duplicate = Fabricate(:account)
    target = Fabricate(:account)
    outgoing = Fabricate(:account_note, account: duplicate)
    incoming = Fabricate(:account_note, target_account: duplicate)
    conflicting = Fabricate(:account_note, account: duplicate, target_account: target, comment: 'Duplicate note')
    kept = Fabricate(:account_note, account: account, target_account: target, comment: 'Keep this private note')

    AccountMerge::Consolidate.reattribute!(from: duplicate, into: account)

    expect(outgoing.reload.account_id).to eq(account.id)
    expect(incoming.reload.target_account_id).to eq(account.id)
    expect(conflicting.reload.account_id).to eq(duplicate.id)
    expect(kept.reload.comment).to eq('Keep this private note')
  end

  it 'moves collection ownership and membership, leaving conflicting rows for duplicate cleanup' do
    duplicate = Fabricate(:account)
    owned = Fabricate(:collection, account: duplicate)
    single = Fabricate(:collection_item, account: duplicate)
    conflicting = Fabricate(:collection_item, account: duplicate, collection: owned)
    existing = Fabricate(:collection_item, account: account, collection: owned)

    AccountMerge::Consolidate.reattribute!(from: duplicate, into: account)

    expect(owned.reload.account_id).to eq(account.id)
    expect(single.reload.account_id).to eq(account.id)
    expect(conflicting.reload.account_id).to eq(duplicate.id)
    expect(existing.reload.account_id).to eq(account.id)
  end
end
