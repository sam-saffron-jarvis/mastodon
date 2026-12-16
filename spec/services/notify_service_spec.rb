# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NotifyService do
  subject { described_class.new.call(recipient, type, activity) }

  let(:user) { Fabricate(:user) }
  let(:recipient) { user.account }
  let(:sender) { Fabricate(:account, domain: 'example.com') }
  let(:activity) { Fabricate(:follow, account: sender, target_account: recipient) }
  let(:type) { :follow }

  it { expect { subject }.to change { Notifications.count }.by(1) }

  it 'does not reuse the first recipient’s push subscription on a second delivery', :aggregate_failures do
    subscription = Fabricate(:web_push_subscription, user: user, data: { alerts: { follow: true } })
    other_recipient = Fabricate(:user).account
    other_follow = Fabricate(:follow, account: sender, target_account: other_recipient)
    service = described_class.new

    expect { service.call(recipient, :follow, activity) }.to change { Web::PushNotificationWorker.jobs.size }.by(1)
    expect { service.call(other_recipient, :follow, other_follow) }.not_to change { Web::PushNotificationWorker.jobs.size }
    expect(Web::PushNotificationWorker.jobs.last.fetch('args')).to eq([subscription.id, Notifications.for_activity(activity).id])
    expect(Notifications.for_activity(other_follow).account_id).to eq(other_recipient.id)
  end

  it 'uses the activity hour and starts a new group at the 12-hour boundary' do
    first_hour = 1.day.ago.beginning_of_hour
    service = described_class.new
    keys = [first_hour, first_hour + 11.hours, first_hour + 12.hours].map do |time|
      follow = Fabricate(:follow, account: Fabricate(:remote_account), target_account: recipient, created_at: time)
      service.call(recipient, :follow, follow)
      Notifications.for_activity(follow).group_key
    end

    expect(keys).to eq([
      "follow-#{first_hour.to_i / 3600}",
      "follow-#{first_hour.to_i / 3600}",
      "follow-#{first_hour.to_i / 3600 + 12}",
    ])
  end

  it 'does not notify when sender is blocked' do
    recipient.block!(sender)
    expect { subject }.to_not change { Notifications.count }
  end

  it 'does not notify when sender is muted with hide_notifications' do
    recipient.mute!(sender, notifications: true)
    expect { subject }.to_not change { Notifications.count }
  end

  it 'does notify when sender is muted without hide_notifications' do
    recipient.mute!(sender, notifications: false)
    expect { subject }.to change { Notifications.count }
  end

  it 'does not notify when sender\'s domain is blocked' do
    recipient.block_domain!(sender.domain)
    expect { subject }.to_not change { Notifications.count }
  end

  it 'does still notify when sender\'s domain is blocked but sender is followed' do
    recipient.block_domain!(sender.domain)
    recipient.follow!(sender)
    expect { subject }.to change { Notifications.count }
  end

  it 'does not notify when sender is silenced and not followed' do
    sender.silence!
    subject
    expect(Notifications.for_activity(activity)).to have_attributes(filtered: true, group_key: nil)
  end

  it 'does not notify when recipient is suspended' do
    AccountLifecycle::Availability.suspend!(recipient)
    expect { subject }.to_not change { Notifications.count }
  end

  it 'does not notify when recipient is deleted' do
    AccountLifecycle::Availability.request_deletion!(recipient)
    expect { subject }.to_not change { Notifications.count }
  end

  describe 'queued delivery' do
    it 'keeps the first notification when an ordinary job is retried', :aggregate_failures do
      job = LocalNotificationWorker.new
      args = [recipient.id, activity.id, 'Follow', 'follow']

      expect { job.perform(*args) }.to change { Notifications.count }.by(1)
      first = Notifications.for_activity(activity)
      expect { job.perform(*args) }.not_to change { Notifications.count }
      expect(Notifications.for_activity(activity).id).to eq(first.id)
    end

    it 'replaces only an update of the same type, activity and recipient', :aggregate_failures do
      status = Fabricate(:status, account: sender)
      prior = Fabricate(:notification, account: recipient, activity: status, type: :update)
      other_type = Fabricate(:notification, account: recipient, activity: status, type: :status)
      other_recipient = Fabricate(:notification, activity: status, type: :update)
      other_activity = Fabricate(:notification, account: recipient, type: :update)

      LocalNotificationWorker.new.perform(recipient.id, status.id, 'Status', 'update')

      expect(Notifications.exists?(prior.id)).to be false
      expect(Notifications.for_activity(status)).to have_attributes(account_id: recipient.id, type: :update)
      expect([other_type, other_recipient, other_activity].map { |notice| Notifications.exists?(notice.id) }).to all(be(true))
    end

    it 'removes the obsolete update without delivering another if the sender is now blocked', :aggregate_failures do
      status = Fabricate(:status, account: sender)
      prior = Fabricate(:notification, account: recipient, activity: status, type: :update)
      recipient.block!(sender)

      expect { LocalNotificationWorker.new.perform(recipient.id, status.id, 'Status', 'update') }.to change { Notifications.count }.by(-1)
      expect(Notifications.exists?(prior.id)).to be false
    end
  end

  describe 'quoted updates' do
    let(:type) { :quoted_update }
    let(:activity) { Fabricate(:status, account: sender) }

    it 'uses the quoted author for both recipient policy and persistence without loading the quote' do
      quote = Fabricate(:quote, status: activity, quoted_status: Fabricate(:status, account: Fabricate(:remote_account)))
      query = NotificationDelivery::Queries::QuotedUpdateSenderId
      expect(query).to receive(:call).with(anything, status_id: activity.id).once.and_call_original
      expect(Quote).not_to receive(:instantiate)

      subject

      expect(Notifications.for_activity(activity)).to have_attributes(from_account_id: quote.quoted_account_id, type: :quoted_update)
    end

    it 'drops a quoted update whose quote has disappeared before delivery' do
      expect { subject }.not_to change { Notifications.count }
    end
  end

  it 'queues conversation and notification effects only after a visible direct mention is saved', :aggregate_failures do
    status = Fabricate(:status, account: sender, visibility: :direct)
    mention = Fabricate(:mention, account: recipient, status: status)
    NotificationPermission.grant!(account_id: recipient.id, from_account_id: sender.id)
    key = "subscribed:timeline:#{recipient.id}:notifications"
    redis.set(key, 1)
    event = nil
    allow(redis).to receive(:publish).and_wrap_original do |publish, channel, value|
      if channel == "timeline:#{recipient.id}:notifications"
        event = [JSON.parse(value).fetch('event'), Notifications.for_activity(mention)&.filtered?]
      end
      publish.call(channel, value)
    end

    described_class.new.call(recipient, :mention, mention)

    expect(event).to eq(['notification', false])
    expect(Notifications.for_activity(mention)).to be_present
    expect(AccountConversation.owned_page(recipient, limit: 1).map(&:last_status_id)).to eq([status.id])
    expect(NotificationRequests.from_sender(recipient.id, sender.id)).to be_nil
  ensure
    redis.del(key) if key
  end

  describe 'reblogs' do
    let(:status)   { Fabricate(:status, account: Fabricate(:account)) }
    let(:activity) { Fabricate(:status, account: sender, reblog: status) }
    let(:type)     { :reblog }

    it 'shows reblogs by default' do
      recipient.follow!(sender)
      expect { subject }.to change { Notifications.count }
    end

    it 'shows reblogs when explicitly enabled' do
      recipient.follow!(sender, reblogs: true)
      expect { subject }.to change { Notifications.count }
    end

    it 'shows reblogs when disabled' do
      recipient.follow!(sender, reblogs: false)
      expect { subject }.to change { Notifications.count }
    end
  end

  context 'with muted and blocked users' do
    let(:asshole)  { Fabricate(:account, username: 'asshole') }
    let(:reply_to) { Fabricate(:status, account: asshole) }
    let(:activity) { Fabricate(:mention, account: recipient, status: Fabricate(:status, account: sender, thread: reply_to)) }
    let(:type)     { :mention }

    it 'does not notify when conversation is muted' do
      recipient.mute_conversation!(activity.status.conversation)
      expect { subject }.to_not change { Notifications.count }
    end

    it 'notifies when another account muted the conversation' do
      Fabricate(:account).mute_conversation!(activity.status.conversation)
      expect { subject }.to change { Notifications.count }
    end

    it 'does not notify when it is a reply to a blocked user' do
      recipient.block!(asshole)
      expect { subject }.to_not change { Notifications.count }
    end
  end

  context 'with sender as recipient' do
    let(:sender) { recipient }

    it 'does not notify when recipient is the sender' do
      expect { subject }.to_not change { Notifications.count }
    end
  end

  describe 'email' do
    before do
      user.settings.update('notification_emails.follow': enabled)
      user.save
    end

    context 'when email notification is enabled' do
      let(:enabled) { true }

      it 'sends email', :inline_jobs do
        emails = capture_emails { subject }

        expect(emails.size)
          .to eq(1)
        expect(emails.first)
          .to have_attributes(
            to: contain_exactly(user.email),
            subject: eq(I18n.t('notification_mailer.follow.subject', name: sender.acct))
          )
      end
    end

    context 'when email notification is disabled' do
      let(:enabled) { false }

      it "doesn't send email" do
        emails = capture_emails { subject }

        expect(emails).to be_empty
      end
    end
  end

  it 'drops a notification when a drop rule and a filter rule both match' do
    NotificationPolicy.create!(account: recipient, for_new_accounts: :drop, for_not_following: :filter)

    expect { subject }.not_to change { Notifications.count }
  end

  it 'does not exempt an allowed sender from explicit blocks' do
    NotificationPermission.grant!(account_id: recipient.id, from_account_id: sender.id)
    recipient.block!(sender)

    expect { subject }.not_to change { Notifications.count }
  end

  it 'reads sender permission and recipient policy once without hydrating a policy record' do
    NotificationPolicy.create!(account: recipient, for_not_following: :filter)
    query = NotificationDelivery::Queries::RecipientPolicy
    expect(query).to receive(:call).with(anything, account_id: recipient.id, from_account_id: sender.id).once.and_call_original
    expect(NotificationPolicy).not_to receive(:from_row)

    subject

    expect(Notifications.for_activity(activity)).to be_filtered
  end

  it 'keeps an explicitly allowed sender visible even when a drop rule matches' do
    NotificationPolicy.create!(account: recipient, for_not_following: :drop)
    NotificationPermission.grant!(account_id: recipient.id, from_account_id: sender.id)

    subject

    expect(Notifications.for_activity(activity)).to have_attributes(filtered: false)
  end

  it 'keeps an established follower’s mention visible while filtering a new follower', :aggregate_failures do
    policy = NotificationPolicy.create!(account: recipient, for_not_followers: :filter)
    established = Fabricate(:remote_account)
    recent = Fabricate(:remote_account)
    travel_to(4.days.ago) { established.follow!(recipient) }
    recent.follow!(recipient)

    mentions = [established, recent].map do |follower|
      status = Fabricate(:status, account: follower)
      mention = Fabricate(:mention, account: recipient, status: status)
      described_class.new.call(recipient, :mention, mention)
      mention
    end

    expect(mentions.map { |mention| Notifications.for_activity(mention) }.pluck(:from_account_id, :filtered)).to contain_exactly([established.id, false], [recent.id, true])
    expect(NotificationRequests.from_sender(recipient.id, established.id)).to be_nil
    expect(NotificationRequests.from_sender(recipient.id, recent.id)).to have_attributes(notifications_count: 1)
    expect(policy.reload.for_not_followers).to eq('filter')
  end

  context 'when the blocked sender has a role' do
    let(:sender) { Fabricate(:user, role: sender_role).account }
    let(:activity) { Fabricate(:mention, status: Fabricate(:status, account: sender)) }
    let(:type) { :mention }

    before do
      recipient.block!(sender)
    end

    context 'when the role is a visible moderator' do
      let(:sender_role) { Fabricate(:user_role, highlighted: true, permissions: UserRole::FLAGS[:manage_users]) }

      it 'does notify' do
        expect { subject }.to change { Notifications.count }
      end
    end

    context 'when the role is a non-visible moderator' do
      let(:sender_role) { Fabricate(:user_role, highlighted: false, permissions: UserRole::FLAGS[:manage_users]) }

      it 'does not notify' do
        expect { subject }.to_not change { Notifications.count }
      end
    end

    context 'when the role is a visible non-moderator' do
      let(:sender_role) { Fabricate(:user_role, highlighted: true) }

      it 'does not notify' do
        expect { subject }.to_not change { Notifications.count }
      end
    end
  end

  context 'with filtered notifications' do
    let(:unknown)  { Fabricate(:account, username: 'unknown') }
    let(:status)   { Fabricate(:status, account: unknown) }
    let(:activity) { Fabricate(:mention, account: recipient, status: status) }
    let(:type)     { :mention }

    before do
      Fabricate(:notification_policy, account: recipient, filter_not_following: true)
    end

    it 'creates a filtered notification' do
      expect { subject }.to change { Notifications.count }
      expect(Notifications.for_activity(activity)).to be_filtered
    end

    context 'when no notification request exists' do
      it 'creates a notification request' do
        expect { subject }.to change(NotificationRequests, :count)
      end
    end

    context 'when a notification request exists' do
      let!(:notification_request) do
        Fabricate(:notification_request, account: recipient, from_account: unknown, last_status: Fabricate(:status, account: unknown))
      end

      it 'updates the existing notification request' do
        expect { subject }.to_not change(NotificationRequests, :count)
        expect(NotificationRequests.find(notification_request.id).last_status).to eq status
      end
    end
  end

  describe NotificationDelivery::Disposition, '#drop?' do
    subject { described_class.new(notification) }

    let(:activity) { Fabricate(:mention, status: Fabricate(:status)) }
    let(:notification) { Fabricate(:notification, type: :mention, activity: activity, from_account: activity.status.account, account: activity.account) }

    describe '#drop' do
      context 'when sender is silenced and recipient has a default policy' do
        before do
          notification.from_account.silence!
        end

        it 'returns false' do
          expect(subject.drop?).to be false
        end
      end

      context 'when sender is silenced and recipient has a policy to ignore silenced accounts' do
        before do
          notification.from_account.silence!
          notification.account.create_notification_policy!(for_limited_accounts: :drop)
        end

        it 'returns true' do
          expect(subject.drop?).to be true
        end
      end

      context 'when sender is considered silenced through `silenced` option and recipient has a policy to ignore silenced accounts' do
        subject { described_class.new(notification, silenced: true) }

        before do
          notification.account.create_notification_policy!(for_limited_accounts: :drop)
        end

        it 'returns true' do
          expect(subject.drop?).to be true
        end
      end

      context 'when sender is new and recipient has a default policy' do
        it 'returns false' do
          expect(subject.drop?).to be false
        end
      end

      context 'when sender is new and recipient has a policy to ignore new accounts' do
        before do
          notification.account.create_notification_policy!(for_new_accounts: :drop)
        end

        it 'returns true' do
          expect(subject.drop?).to be true
        end
      end

      context 'when sender is new and followed and recipient has a policy to ignore new accounts' do
        before do
          notification.account.create_notification_policy!(for_new_accounts: :drop)
          notification.account.follow!(notification.from_account)
        end

        it 'returns false' do
          expect(subject.drop?).to be false
        end
      end

      context 'when recipient has blocked sender' do
        before do
          notification.account.block!(notification.from_account)
        end

        it 'returns true' do
          expect(subject.drop?).to be true
        end
      end

      context 'with bot policies' do
        let(:bot_sender) { Fabricate(:account, bot: true) }
        let(:human_sender) { Fabricate(:account, bot: false) }
        let(:original_status) { Fabricate(:status) }
        let(:recipient) { Fabricate(:account) }

        def reblog_notification(from)
          activity = Fabricate(:status, account: from, reblog: original_status)
          Fabricate(:notification, type: :reblog, activity: activity, from_account: from, account: recipient)
        end

        before do
          recipient.create_notification_policy!(
            for_not_following: :accept,
            for_not_followers: :accept,
            for_new_accounts: :accept,
            for_private_mentions: :accept,
            for_limited_accounts: :accept,
            for_bots: bots_policy
          )
        end

        context 'when recipient is dropping bots' do
          let(:bots_policy) { :drop }

          it 'drops bot reblogs' do
            notification = reblog_notification(bot_sender)
            expect(described_class.new(notification).drop?).to be true
          end

          it 'keeps human reblogs' do
            notification = reblog_notification(human_sender)
            expect(described_class.new(notification).drop?).to be false
          end
        end

        context 'when recipient is filtering bots' do
          let(:bots_policy) { :filter }

          it 'does not drop bot reblogs' do
            notification = reblog_notification(bot_sender)
            expect(described_class.new(notification).drop?).to be false
          end
        end

        context 'when recipient is accepting bots' do
          let(:bots_policy) { :accept }

          it 'does not drop bot reblogs' do
            notification = reblog_notification(bot_sender)
            expect(described_class.new(notification).drop?).to be false
          end
        end
      end
    end
  end

  describe NotificationDelivery::Disposition, '#filter?' do
    subject { described_class.new(notification) }

    let(:activity) { Fabricate(:mention, status: Fabricate(:status)) }
    let(:notification) { Fabricate(:notification, type: :mention, activity: activity, from_account: activity.status.account, account: activity.account) }

    describe '#filter?' do
      context 'when sender is silenced' do
        before do
          notification.from_account.silence!
        end

        it 'returns true' do
          expect(subject.filter?).to be true
        end

        context 'when recipient follows sender' do
          before do
            notification.account.follow!(notification.from_account)
          end

          it 'returns false' do
            expect(subject.filter?).to be false
          end
        end

        context 'when recipient is allowing limited accounts' do
          before do
            notification.account.create_notification_policy!(for_limited_accounts: :accept)
          end

          it 'returns false' do
            expect(subject.filter?).to be false
          end
        end
      end

      context 'when sender is considered silenced through the `silenced` option' do
        subject { described_class.new(notification, silenced: true) }

        it 'returns true' do
          expect(subject.filter?).to be true
        end

        context 'when recipient follows sender' do
          before do
            notification.account.follow!(notification.from_account)
          end

          it 'returns false' do
            expect(subject.filter?).to be false
          end
        end

        context 'when recipient is allowing limited accounts' do
          before do
            notification.account.create_notification_policy!(for_limited_accounts: :accept)
          end

          it 'returns false' do
            expect(subject.filter?).to be false
          end
        end
      end

      context 'when recipient is filtering not-followed senders' do
        before do
          Fabricate(:notification_policy, account: notification.account, filter_not_following: true)
        end

        it 'returns true' do
          expect(subject.filter?).to be true
        end

        context 'when sender has permission' do
          before do
            NotificationPermission.grant!(account_id: notification.account.id, from_account_id: notification.from_account.id)
          end

          it 'returns false' do
            expect(subject.filter?).to be false
          end
        end

        context 'when sender is a moderator' do
          let(:sender_role) { Fabricate(:user_role, highlighted: true, permissions: UserRole::FLAGS[:manage_users]) }
          let(:sender) { Fabricate(:user, role: sender_role).account }
          let(:activity) { Fabricate(:mention, status: Fabricate(:status, account: sender)) }

          it 'returns false' do
            expect(subject.filter?).to be false
          end
        end

        context 'when sender is followed by recipient' do
          before do
            notification.account.follow!(notification.from_account)
          end

          it 'returns false' do
            expect(subject.filter?).to be false
          end
        end
      end

      context 'when recipient is filtering not-followers' do
        before do
          Fabricate(:notification_policy, account: notification.account, filter_not_followers: true)
        end

        it 'returns true' do
          expect(subject.filter?).to be true
        end

        context 'when sender has permission' do
          before do
            NotificationPermission.grant!(account_id: notification.account.id, from_account_id: notification.from_account.id)
          end

          it 'returns false' do
            expect(subject.filter?).to be false
          end
        end

        context 'when sender follows recipient' do
          before do
            notification.from_account.follow!(notification.account)
          end

          it 'returns true' do
            expect(subject.filter?).to be true
          end
        end

        context 'when sender follows recipient for longer than 3 days' do
          before do
            follower = notification.from_account
            recipient = notification.account
            travel_to(4.days.ago) { follower.follow!(recipient) }
          end

          it 'returns false' do
            expect(subject.filter?).to be false
          end
        end
      end

      context 'when recipient is filtering new accounts' do
        before do
          Fabricate(:notification_policy, account: notification.account, filter_new_accounts: true)
        end

        it 'returns true' do
          expect(subject.filter?).to be true
        end

        context 'when sender has permission' do
          before do
            NotificationPermission.grant!(account_id: notification.account.id, from_account_id: notification.from_account.id)
          end

          it 'returns false' do
            expect(subject.filter?).to be false
          end
        end

        context 'when sender is older than 30 days' do
          before do
            notification.from_account.update(created_at: 31.days.ago)
          end

          it 'returns false' do
            expect(subject.filter?).to be false
          end
        end
      end

      context 'when recipient is not filtering anyone' do
        before do
          Fabricate(:notification_policy, account: notification.account)
        end

        it 'returns false' do
          expect(subject.filter?).to be false
        end
      end

      context 'when recipient is filtering unsolicited private mentions' do
        before do
          Fabricate(:notification_policy, account: notification.account, filter_private_mentions: true)
        end

        context 'when notification is not a private mention' do
          it 'returns false' do
            expect(subject.filter?).to be false
          end
        end

        context 'when notification is a private mention' do
          before do
            post = notification.target_status
            post.visibility = :direct
            post.save!
          end

          it 'returns true' do
            expect(subject.filter?).to be true
          end

          context 'when the message chain is initiated by recipient, but sender is not mentioned' do
            before do
              original_status = Fabricate(:status, account: notification.account, visibility: :direct)
              post = notification.target_status
              post.thread = original_status
              post.save!
            end

            it 'returns true' do
              expect(subject.filter?).to be true
            end
          end

          context 'when the message chain is initiated by recipient, and sender is mentioned' do
            before do
              original_status = Fabricate(:status, account: notification.account, visibility: :direct)
              post = notification.target_status
              post.thread = original_status
              post.save!
              Fabricate(:mention, status: original_status, account: notification.from_account)
            end

            it 'returns false' do
              expect(subject.filter?).to be false
            end
          end

          context 'when the sender is mentioned in an unrelated message chain' do
            before do
              original_status = Fabricate(:status, visibility: :direct)
              intermediary_status = Fabricate(:status, visibility: :direct, thread: original_status)
              post = notification.target_status
              post.thread = intermediary_status
              post.save!
              Fabricate(:mention, status: original_status, account: notification.from_account)
            end

            it 'returns true' do
              expect(subject.filter?).to be true
            end
          end
        end
      end

      context 'with bot policies' do
        let(:bot_sender) { Fabricate(:account, bot: true) }
        let(:human_sender) { Fabricate(:account, bot: false) }
        let(:original_status) { Fabricate(:status) }
        let(:recipient) { Fabricate(:account) }

        def reblog_notification(from)
          activity = Fabricate(:status, account: from, reblog: original_status)
          Fabricate(:notification, type: :reblog, activity: activity, from_account: from, account: recipient)
        end

        before do
          recipient.create_notification_policy!(
            for_not_following: :accept,
            for_not_followers: :accept,
            for_new_accounts: :accept,
            for_private_mentions: :accept,
            for_limited_accounts: :accept,
            for_bots: bots_policy
          )
        end

        context 'when recipient is dropping bots' do
          let(:bots_policy) { :drop }

          it 'does not filter bot reblogs' do
            notification = reblog_notification(bot_sender)
            expect(described_class.new(notification).filter?).to be false
          end
        end

        context 'when recipient is filtering bots' do
          let(:bots_policy) { :filter }

          it 'filters bot reblogs' do
            notification = reblog_notification(bot_sender)
            expect(described_class.new(notification).filter?).to be true
          end

          it 'keeps human reblogs' do
            notification = reblog_notification(human_sender)
            expect(described_class.new(notification).filter?).to be false
          end
        end

        context 'when recipient is accepting bots' do
          let(:bots_policy) { :accept }

          it 'does not filter bot reblogs' do
            notification = reblog_notification(bot_sender)
            expect(described_class.new(notification).filter?).to be false
          end
        end
      end
    end
  end
end
