# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Notification do
  describe '#target_status' do
    let(:notification) { Fabricate(:notification, activity: activity) }
    let(:status)       { Fabricate(:status) }
    let(:reblog)       { Fabricate(:status, reblog: status) }
    let(:favourite)    { Fabricate(:favourite, status: status) }
    let(:mention)      { Fabricate(:mention, status: status) }

    context 'when Activity is reblog' do
      let(:activity) { reblog }

      it 'returns status' do
        expect(notification.target_status).to eq status
      end
    end

    context 'when Activity is favourite' do
      let(:type)     { :favourite }
      let(:activity) { favourite }

      it 'returns status' do
        expect(notification.target_status).to eq status
      end
    end

    context 'when Activity is mention' do
      let(:activity) { mention }

      it 'returns status' do
        expect(notification.target_status).to eq status
      end
    end
  end

  describe '#type' do
    it 'returns :reblog for a Status' do
      notification = described_class.new(activity: Status.new)
      expect(notification.type).to eq :reblog
    end

    it 'returns :mention for a Mention' do
      notification = described_class.new(activity: Mention.new)
      expect(notification.type).to eq :mention
    end

    it 'returns :favourite for a Favourite' do
      notification = described_class.new(activity: FavouriteEntry.new)
      expect(notification.type).to eq :favourite
    end

    it 'returns :follow for a Follow' do
      notification = described_class.new(activity: Follow.new)
      expect(notification.type).to eq :follow
    end
  end

  describe 'Setting account from activity_type' do
    context 'when activity_type is a Status' do
      it 'sets the notification from_account correctly' do
        status = Fabricate(:status)

        notification = Fabricate.build(:notification, activity_type: 'Status', activity: status)

        expect(notification.from_account).to eq(status.account)
      end
    end

    context 'when the notification is a quoted post update notification' do
      it 'sets the notification from_account correctly' do
        status = Fabricate(:status)
        quote = Fabricate(:quote, quoted_status: status)

        notification = Fabricate.build(:notification, activity_type: 'Status', type: 'quoted_update', activity: quote.status)

        expect(notification.from_account).to eq(status.account)
      end
    end

    context 'when activity_type is a Follow' do
      it 'sets the notification from_account correctly' do
        follow = Fabricate(:follow)

        notification = Fabricate.build(:notification, activity_type: 'Follow', activity: follow)

        expect(notification.from_account).to eq(follow.account)
      end
    end

    context 'when activity_type is a Favourite' do
      it 'sets the notification from_account correctly' do
        favourite = Fabricate(:favourite)

        notification = Fabricate.build(:notification, activity_type: 'Favourite', activity: favourite)

        expect(notification.from_account).to eq(favourite.account)
      end
    end

    context 'when activity_type is a FollowRequest' do
      it 'sets the notification from_account correctly' do
        follow_request = fabricate_follow_request

        notification = Fabricate.build(:notification, activity_type: 'FollowRequest', activity: follow_request)

        expect(notification.from_account).to eq(follow_request.account)
      end
    end

    context 'when activity_type is a Poll' do
      it 'sets the notification from_account correctly' do
        poll = Fabricate(:poll)

        notification = Fabricate.build(:notification, activity_type: 'Poll', activity: poll)

        expect(notification.from_account).to eq(poll.account)
      end
    end

    context 'when activity_type is a Report' do
      it 'sets the notification from_account correctly' do
        report = Fabricate(:report)

        notification = Fabricate.build(:notification, activity_type: 'Report', activity: report)

        expect(notification.from_account).to eq(report.account)
      end
    end

    context 'when activity_type is a Mention' do
      it 'sets the notification from_account correctly' do
        mention = Fabricate(:mention)

        notification = Fabricate.build(:notification, activity_type: 'Mention', activity: mention)

        expect(notification.from_account).to eq(mention.status.account)
      end
    end

    context 'when activity_type is an Account' do
      it 'sets the notification from_account correctly' do
        account = Fabricate(:account)

        notification = Fabricate.build(:notification, activity_type: 'Account', account: account)

        expect(notification.account).to eq(account)
      end
    end

    context 'when activity_type is an AccountWarning' do
      it 'sets the notification from_account to the recipient of the notification' do
        account = Fabricate(:account)
        account_warning = Fabricate(:account_warning, target_account: account)

        notification = Fabricate.build(:notification, activity_type: 'AccountWarning', activity: account_warning, account: account)

        expect(notification.from_account).to eq(account)
      end
    end
  end

  describe 'grouped inbox paging by max ID' do
    let(:account) { Fabricate(:account) }

    let!(:notifications) do
      ['group-1', 'group-1', nil, 'group-2', nil, 'group-1', 'group-2', 'group-1']
        .map { |group_key| Fabricate(:notification, account: account, group_key: group_key) }
    end

    context 'without since_id or max_id' do
      it 'returns the most recent notifications, only keeping one notification per group' do
        expect(grouped_page_ids(account))
          .to eq [notifications[7], notifications[6], notifications[4], notifications[2]].pluck(:id)
      end
    end

    context 'with since_id' do
      it 'returns the most recent notifications, only keeping one notification per group' do
        expect(grouped_page_ids(account, since_id: notifications[4].id))
          .to eq [notifications[7], notifications[6]].pluck(:id)
      end
    end

    context 'with max_id' do
      it 'returns the most recent notifications after max_id, only keeping one notification per group' do
        expect(grouped_page_ids(account, max_id: notifications[7].id))
          .to eq [notifications[6], notifications[5], notifications[4], notifications[2]].pluck(:id)
      end
    end
  end

  describe 'grouped inbox paging by min ID' do
    let(:account) { Fabricate(:account) }

    let!(:notifications) do
      ['group-1', 'group-1', nil, 'group-2', nil, 'group-1', 'group-2', 'group-1']
        .map { |group_key| Fabricate(:notification, account: account, group_key: group_key) }
    end

    context 'with a lower bound before all notifications' do
      it 'returns the oldest notifications, only keeping one notification per group' do
        expect(grouped_page_ids(account, min_id: notifications.first.id - 1))
          .to eq [notifications[4], notifications[3], notifications[2], notifications[0]].pluck(:id)
      end
    end

    context 'with both min_id and max_id' do
      it 'returns the oldest notifications, stopping at max_id, only keeping one notification per group' do
        expect(grouped_page_ids(account, min_id: notifications.first.id - 1, max_id: notifications[4].id))
          .to eq [notifications[3], notifications[2], notifications[0]].pluck(:id)
      end
    end

    context 'with min_id' do
      it 'returns the most oldest notifications after min_id, only keeping one notification per group' do
        expect(grouped_page_ids(account, min_id: notifications[0].id))
          .to eq [notifications[4], notifications[3], notifications[2], notifications[1]].pluck(:id)
      end
    end
  end

  def grouped_page_ids(account, **cursors)
    GroupedNotificationPage.new(account.id, limit: 4, filters: {}, cursors:, include_filtered: true).load.map(&:id)
  end

  describe '#reassign_sender!' do
    it 'does not re-filter an already accepted notification when moving its sender', :aggregate_failures do
      source = Fabricate(:account)
      survivor = Fabricate(:account)
      recipient = Fabricate(:account)
      mention = Fabricate(:mention, account: recipient, status: Fabricate(:status, account: source))
      notice = Fabricate(:notification, account: recipient, activity: mention, filtered: true, type: :mention)

      UnfilterNotificationsWorker.new.perform(recipient.id, source.id)
      expect(notice).to be_filtered # Snapshot from before the merge job.

      Notifications.reassign_sender!(notice, survivor.id)

      expect(Notifications.find(notice.id)).to have_attributes(from_account_id: survivor.id, filtered: false, activity_id: mention.id, type: :mention)
    end

    it 'does not overwrite a sender that changed since the notification was read' do
      notice = Fabricate(:notification)
      stale = Notifications.find(notice.id)
      current_sender = Fabricate(:account)
      Notifications.reassign_sender!(notice, current_sender.id)

      Notifications.reassign_sender!(stale, Fabricate(:account).id)

      expect(Notifications.find(notice.id).from_account_id).to eq(current_sender.id)
    end
  end

  it 'reconciles the current sender when destroying an older notification snapshot', :aggregate_failures do
    notice = Fabricate(:notification, filtered: true, type: :mention)
    stale = Notifications.find(notice.id)
    new_sender = Fabricate(:account)
    Notifications.reassign_sender!(notice, new_sender.id)
    request = NotificationRequests.record_filtered!(account_id: notice.account_id, from_account_id: new_sender.id, last_status_id: notice.activity_id)

    NotificationDelivery::Removal.one(id: stale.id, account_id: stale.account_id)

    expect(Notifications.exists?(notice.id)).to be false
    expect(NotificationRequests.exists?(request.id)).to be false
  end

  it 'does not erase a notification moved to a surviving sender during account cleanup' do
    sender = Fabricate(:account)
    survivor = Fabricate(:account)
    moved, removed = Array.new(2) do
      Fabricate(:notification, activity: Fabricate(:status, account: sender), type: :mention, filtered: true)
    end
    request = NotificationRequests.record_filtered!(account_id: moved.account_id, from_account_id: sender.id, last_status_id: moved.activity_id)
    received = Fabricate(:notification, account: sender, type: :mention, filtered: true)
    incoming = Fabricate(:notification_request, account: sender, from_account: received.from_account)
    NotificationPermission.grant!(account_id: sender.id, from_account_id: survivor.id)
    NotificationPermission.grant!(account_id: survivor.id, from_account_id: sender.id)
    allow(AccountQueries::Delete).to receive(:call).and_raise('delete failed')

    expect { sender.destroy! }.to raise_error('delete failed')
    expect(Notifications.exists?(received.id)).to be(true)
    expect(NotificationRequests.exists?(incoming.id)).to be(true)
    expect(NotificationPermission.allowed?(sender.id, survivor.id)).to be(true)
    expect(Notifications.exists?(moved.id)).to be(true)
    expect(NotificationRequests.exists?(request.id)).to be(true)

    Notifications.reassign_sender!(moved, survivor.id)
    NotificationRequests.reassign_sender!(request, survivor.id)
    allow(AccountQueries::Delete).to receive(:call).and_call_original
    sender.destroy!

    expect(Notifications.exists?(removed.id)).to be(false)
    expect(Notifications.exists?(received.id)).to be(false)
    expect(NotificationRequests.exists?(incoming.id)).to be(false)
    expect(NotificationPermission.allowed?(sender.id, survivor.id)).to be(false)
    expect(NotificationPermission.allowed?(survivor.id, sender.id)).to be(false)
    expect(Notifications.find(moved.id).from_account_id).to eq(survivor.id)
    expect(NotificationRequests.find(request.id).from_account_id).to eq(survivor.id)
  end

  describe '.destroy_for_activity' do
    it 'reconciles each affected inbox request across batches but retains unrelated notifications', :aggregate_failures do
      sender = Fabricate(:account)
      first = Fabricate(:account)
      second = Fabricate(:account)
      activity = Fabricate(:status, account: sender)
      another_activity = Fabricate(:status, account: sender)
      removed = [first, second].map do |recipient|
        Fabricate(:notification, account: recipient, activity:, type: :mention, filtered: true)
      end
      retained = Fabricate(:notification, account: second, activity: another_activity, type: :mention, filtered: true)
      first_request = Fabricate(:notification_request, account: first, from_account: sender, last_status: activity)
      second_request = Fabricate(:notification_request, account: second, from_account: sender, last_status: another_activity)
      stub_const('NotificationDelivery::Removal::BATCH_SIZE', 1)

      Notifications.destroy_for_activity(activity)

      expect(removed.map { |notification| Notifications.exists?(notification.id) }).to all(be(false))
      expect(NotificationRequests.exists?(first_request.id)).to be(false)
      expect(NotificationRequests.find(second_request.id).notifications_count).to eq(1)
      expect(Notifications.find(retained.id)).to be_filtered
    end
  end

  context 'with the standalone writer', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'delivers a filtered mention and dismisses it using only existing production grants', :aggregate_failures do
      recipient = Fabricate(:user).account
      sender = Fabricate(:remote_account)
      status = Fabricate(:status, account: sender, visibility: :direct)
      mention = Fabricate(:mention, account: recipient, status: status)

      with_standalone_writer do
        LocalNotificationWorker.new.perform(recipient.id, mention.id, 'Mention', 'mention')
        notification = Notifications.for_activity(mention)
        pending = NotificationRequests.from_sender(recipient.id, sender.id)

        expect(notification).to have_attributes(account_id: recipient.id, filtered: true, group_key: nil)
        expect(pending).to have_attributes(last_status_id: status.id, notifications_count: 1)
        expect { NotificationInbox.dismiss(sender.id, notification.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
        expect(Notifications.exists?(notification.id)).to be true

        NotificationInbox.dismiss(recipient.id, notification.id)

        expect(Notifications.exists?(notification.id)).to be false
        expect(NotificationRequests.exists?(pending.id)).to be false
      end
    end

    it 'recounts after a concurrent dismissal commits without replacing the last status', :aggregate_failures do
      recipient = Fabricate(:account)
      sender = Fabricate(:account)
      notices = Array.new(3) do
        Fabricate(:notification, account: recipient, activity: Fabricate(:status, account: sender), type: :mention, filtered: true)
      end
      request = Fabricate(:notification_request, account: recipient, from_account: sender, last_status: notices.last.activity)
      first_dismissal = Thread.current
      second_dismissal = nil

      with_standalone_writer do
        allow(NotificationRequests).to receive(:filtered_count).and_wrap_original do |count, *args, **kwargs|
          remaining = count.call(*args, **kwargs)
          if Thread.current == first_dismissal
            second_dismissal = Thread.new { NotificationInbox.dismiss(recipient.id, notices[1].id) }
            deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
            # On the old path the other dismissal commits here. With the fix
            # it waits for this transaction before taking its count snapshot.
            until second_dismissal.join(0.01) || wait_for_lock_waiter(timeout: 0)
              raise 'dismissal did not finish or wait for the request lock' if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            end
          end
          remaining
        end

        NotificationInbox.dismiss(recipient.id, notices.first.id)
        second_dismissal.value
      end

      expect(notices.map { |notice| Notifications.exists?(notice.id) }).to eq([false, false, true])
      expect(NotificationRequests.find(request.id)).to have_attributes(notifications_count: 1, account_id: recipient.id, from_account_id: sender.id, last_status_id: notices.last.activity_id)
    ensure
      second_dismissal&.join
    end

    it 'uses only the granted owner-and-sender write when removing a blocked sender’s notifications' do
      recipient = Fabricate(:account)
      sender = Fabricate(:account)
      other_status = Fabricate(:status)
      sender_status = Fabricate(:status, account: sender)
      blocked = Fabricate(:notification, account: recipient, activity: sender_status)
      other_sender = Fabricate(:notification, account: recipient, activity: other_status)
      other_recipient = Fabricate(:notification, activity: sender_status)

      with_standalone_writer { NotificationInbox.remove_from_sender(recipient.id, sender.id) }

      expect(Notifications.exists?(blocked.id)).to be(false)
      expect(Notifications.exists?(other_sender.id)).to be(true)
      expect(Notifications.exists?(other_recipient.id)).to be(true)
    end
  end

  it 'keeps preloaded nil values without querying, then replaces them on reload' do
    status = Fabricate(:status)
    notification = Fabricate(:notification, type: :status, activity: status)
    notification.preload_from_account(nil)
    notification.preload_status(nil)

    events = capture_notifications('sql.qsql') do
      expect(notification.from_account).to be_nil
      expect(notification.target_status).to be_nil
    end
    expect(events).to be_empty
    expect(Notifications.find(notification.id)).to have_attributes(from_account: status.account, target_status: status)
  end

  describe '.preload_cache_collection_target_statuses' do
    subject do
      described_class.preload_cache_collection_target_statuses(notifications) do |target_statuses|
        @hydrated_targets = HomeStatusPage.preload(Status.find_many(target_statuses.map(&:id))).index_by(&:id)
        @hydrated_targets.values
      end
    end

    context 'when notifications are empty' do
      let(:notifications) { [] }

      it 'returns []' do
        expect(subject).to eq []
      end
    end

    context 'when notifications are present' do
      before do
        notifications.map! { |notification| Notifications.find(notification.id) }
      end

      let(:mention) { Fabricate(:mention) }
      let(:status) { Fabricate(:status) }
      let(:reblog) { Fabricate(:status, reblog: Fabricate(:status)) }
      let(:follow) { Fabricate(:follow) }
      let(:follow_request) { fabricate_follow_request }
      let(:favourite) { Fabricate(:favourite) }
      let(:poll) { Fabricate(:poll) }

      let(:notifications) do
        [
          Fabricate(:notification, type: :mention, activity: mention),
          Fabricate(:notification, type: :status, activity: status),
          Fabricate(:notification, type: :reblog, activity: reblog),
          Fabricate(:notification, type: :follow, activity: follow),
          Fabricate(:notification, type: :follow_request, activity: follow_request),
          Fabricate(:notification, type: :favourite, activity: favourite),
          Fabricate(:notification, type: :poll, activity: poll),
        ]
      end

      context 'with a preloaded target status and a cached status' do
        it 'attaches the hydrated targets to the correct activity types' do
          hydrated = subject
          expected = [mention_attributes, status_attributes, reblog_attributes, follow_attributes,
                      follow_request_attributes, favourite_attributes, poll_attributes]

          events = capture_notifications('sql.qsql') do
            expect(hydrated).to contain_exactly(*expected)
            hydrated.filter_map(&:target_status).each do |target|
              expect(target).to equal(@hydrated_targets.fetch(target.id))
              expect(target.account.id).to eq(target.account_id)
            end
          end
          expect(events).to be_empty
        end

        def mention_attributes
          have_attributes(
            type: :mention,
            target_status: eq(mention.status),
            mention: have_attributes(status: eq(mention.status))
          )
        end

        def status_attributes
          have_attributes(
            type: :status,
            target_status: eq(status)
          )
        end

        def reblog_attributes
          have_attributes(
            type: :reblog,
            status: have_attributes(reblog: eq(reblog.reblog)),
            target_status: eq(reblog.reblog)
          )
        end

        def follow_attributes
          have_attributes(
            type: :follow,
            target_status: be_nil
          )
        end

        def follow_request_attributes
          have_attributes(
            type: :follow_request,
            target_status: be_nil
          )
        end

        def favourite_attributes
          have_attributes(
            type: :favourite,
            target_status: eq(favourite.status)
          )
        end

        def poll_attributes
          have_attributes(
            type: :poll,
            poll: have_attributes(status: eq(poll.status)),
            target_status: eq(poll.status)
          )
        end
      end
    end
  end
end
