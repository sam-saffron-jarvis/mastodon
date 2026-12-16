# frozen_string_literal: true

class NotifyService < BaseService
  # TODO: the severed_relationships and annual_report types probably warrants email notifications
  NON_EMAIL_TYPES = %i(
    admin.report
    admin.sign_up
    update
    quoted_update
    poll
    status
    moderation_warning
    severed_relationships
    annual_report
    added_to_collection
    collection_update
  ).freeze

  def call(recipient, type, activity, silenced: nil, **)
    user = recipient.user
    if !user && recipient.id
      user = User.find_by(account_id: recipient.id)
      recipient.user = user if user
    end
    return unless user

    notification = Notification.new(account: recipient, type:, activity:)
    return unless notification.from_account_id

    disposition = NotificationDelivery::Disposition.new(notification, silenced:)
    return if disposition.drop?

    notification.filtered = disposition.filter?
    notification.group_key = NotificationDelivery::GroupKey.for(notification)
    notification.save!

    # The underlying activity can be missing after the write.
    return if notification.activity.nil?

    if notification.filtered?
      record_request(notification)
    else
      deliver(notification, recipient, user)
    end
  rescue Mastodon::Persistence::RecordInvalid
    nil
  end

  private

  def record_request(notification)
    return unless %i(mention quote).include?(notification.type)

    account_id = notification.account_id
    from_account_id = notification.from_account_id
    request = NotificationRequests.from_sender(account_id, from_account_id) || NotificationRequest.new(account_id:, from_account_id:)
    request.last_status_id = notification.target_status.id
    request.save
  end

  def deliver(notification, recipient, user)
    stream = NotificationDelivery::Stream
    stream.publish(recipient.id, :notification) { InlineRenderer.render(notification, recipient, :notification) }

    # Keep the subscription snapshot scoped to this recipient and delivery.
    subscriptions = Web::PushSubscription.for_user(user.id)
    Web::PushNotificationWorker.push_bulk(subscriptions.select { |subscription| subscription.pushable?(notification) }) do |subscription|
      [subscription.id, notification.id]
    end

    if notification.type == :mention && notification.target_status.direct_visibility?
      AccountConversation.add_status(recipient.id, notification.target_status)
    end

    online = stream.subscribed?(recipient.id) || subscriptions.any?
    send_email(notification, user.settings) if !online || user.settings.always_send_emails
  end

  def send_email(notification, settings)
    type = notification.type
    return if NON_EMAIL_TYPES.include?(type) || !settings["notification_emails.#{type}"] || !NotificationMailer.respond_to?(type)

    NotificationMailer
      .with(recipient_id: notification.account_id, notification_id: notification.id)
      .public_send(type)
      .deliver_later(wait: 2.minutes)
  end
end
