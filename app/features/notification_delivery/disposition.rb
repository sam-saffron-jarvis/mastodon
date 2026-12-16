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

      matches_policy?('drop')
    end

    def filter?
      !staff_mention? && matches_policy?('filter')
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

    def policy
      return @policy if defined?(@policy)

      @policy = Notifications.read do |db|
        Queries::RecipientPolicy.call(db, account_id: @recipient.id, from_account_id: @sender.id)
      end
    end

    def matches_policy?(action)
      return false unless Notification::PROPERTIES.fetch(@type)[:filterable] && policy

      action = NotificationPolicy::ENUM_VALUES.fetch(action)
      (rule(:for_limited_accounts) == action && (@silenced || @sender.silenced?) && not_following?) ||
        (rule(:for_not_following) == action && not_following?) ||
        (rule(:for_not_followers) == action && not_established_follower?) ||
        (rule(:for_new_accounts) == action && @sender.created_at > NEW_ACCOUNT_THRESHOLD.ago && not_following?) ||
        (rule(:for_private_mentions) == action && not_following? && unsolicited_private_mention?) ||
        (rule(:for_bots) == action && @sender.bot? && not_following?)
    end

    def rule(field)
      policy.public_send(field) || NotificationPolicy::ENUM_VALUES.fetch(NotificationPolicy::DEFAULT_BEHAVIORS.fetch(field))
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
      Notifications.read do |db|
        Queries::RepliesToPrivateMention.call(db, id: reply_to, recipient_id: @recipient.id, sender_id: @sender.id, depth_limit: 100)
      end
    end
  end
end
