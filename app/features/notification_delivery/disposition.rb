# frozen_string_literal: true

module NotificationDelivery
  # Decide whether to drop, filter, or deliver this occurrence. Hard blocks
  # precede recipient policy, and a drop rule always wins over a filter rule.
  class Disposition
    NEW_ACCOUNT_THRESHOLD = 30.days.freeze
    NEW_FOLLOWER_THRESHOLD = 3.days.freeze
    SELF_TYPES = %i(poll severed_relationships moderation_warning annual_report).freeze

    def initialize(notification, silenced: false)
      @notification = notification
      @type = notification.type
      @recipient = notification.account
      @sender = notification.from_account
      @silenced = silenced
    end

    def drop?
      return true if @recipient.unavailable? || !@sender || (@recipient.id == @sender.id && SELF_TYPES.exclude?(@type))
      return false if staff_mention?
      return true if domain_blocked? || @recipient.blocking?(@sender) || @recipient.muting_notifications?(@sender)
      return true if conversation_muted? || (@type == :mention && FeedManager.instance.filter?(:mentions, target_status, @recipient))

      policy_applies? && matches_policy?('drop')
    end

    def filter?
      !staff_mention? && policy_applies? && matches_policy?('filter')
    end

    private

    def staff_mention?
      return false unless @type == :mention
      return @staff_mention if defined?(@staff_mention)

      if @sender&.local?
        sender_user = @sender.user
        unless sender_user
          sender_user = User.find_by(account_id: @sender.id)
          @sender.user = sender_user if sender_user
        end
        @staff_mention = !!sender_user&.role&.bypass_block?(@recipient.user&.role)
      else
        @staff_mention = false
      end
    end

    def policy_applies?
      return @policy_applies if defined?(@policy_applies)

      @policy_applies = Notification::PROPERTIES.fetch(@type)[:filterable] && !NotificationPermission.allowed?(@recipient.id, @sender.id)
    end

    def matches_policy?(action)
      policy = @policy ||= NotificationPolicy.find_or_initialize_by(account: @recipient)
      (policy.for_limited_accounts == action && (@silenced || @sender.silenced?) && not_following?) ||
        (policy.for_not_following == action && not_following?) ||
        (policy.for_not_followers == action && not_established_follower?) ||
        (policy.for_new_accounts == action && @sender.created_at > NEW_ACCOUNT_THRESHOLD.ago && not_following?) ||
        (policy.for_private_mentions == action && not_following? && unsolicited_private_mention?) ||
        (policy.for_bots == action && @sender.bot? && not_following?)
    end

    def not_following?
      return @not_following if defined?(@not_following)

      @not_following = !@recipient.following?(@sender)
    end

    def not_established_follower?
      follow = Follow.find_pair(@sender, @recipient)
      follow.nil? || follow.created_at > NEW_FOLLOWER_THRESHOLD.ago
    end

    def domain_blocked?
      @recipient.domain_blocking?(@sender.domain) && not_following?
    end

    def target_status
      return @target_status if defined?(@target_status)

      @target_status = @notification.target_status
    end

    def conversation_muted?
      target_status && @recipient.muting_conversation?(target_status.conversation)
    end

    def unsolicited_private_mention?
      @type == :mention && target_status.direct_visibility? && !response_to_recipient?
    end

    def response_to_recipient?
      reply_to = target_status.in_reply_to_id
      return false unless reply_to

      # A conversation can involve several people. A direct mention of the
      # sender by the recipient within 100 intervening posts makes it solicited.
      Notification.read do |db|
        Queries::RepliesToPrivateMention.call(db, id: reply_to, recipient_id: @recipient.id, sender_id: @sender.id, depth_limit: 100)
      end
    end
  end
end
