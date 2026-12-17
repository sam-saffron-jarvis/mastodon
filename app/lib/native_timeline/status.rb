# frozen_string_literal: true

module NativeTimeline
  # Only the interface used by the shared formatters and the native renderer.
  class Status
    VISIBILITIES = %w(public unlisted private direct limited).freeze

    Mention = Struct.new(:account_id, :account)
    QUOTE_STATES = %w(pending accepted rejected revoked deleted).freeze

    Quote = Struct.new(:state, :legacy, :quoted_account_id, :quoted_status_id, :quoted_status) do
      def accepted?
        state == 'accepted'
      end

      def acceptable?
        accepted? || !legacy
      end
    end

    attr_reader :row, :account, :active_mentions

    delegate :id, :account_id, :conversation_id, :reblog_of_id, :poll_id,
             :ordered_media_attachment_ids, :in_reply_to_id, :in_reply_to_account_id,
             :uri, :url, :text, :spoiler_text, :quote_approval_policy, to: :row

    def initialize(row, statuses, accounts, mentions, attachments)
      @row = row
      @statuses = statuses
      @account = accounts[row.account_id]
      @active_mentions = mentions.map { |mention| Mention.new(mention.account_id, accounts[mention.account_id]) }
      @attachments = attachments
    end

    def emoji_text
      @emoji_text ||= [spoiler_text, text, *(@attachments.poll_row(self)&.options)].join(' ')
    end

    def local?
      row.local || uri.nil?
    end

    def object_type
      in_reply_to_id || row.reply ? :comment : :note
    end

    def to_param
      id.to_s
    end

    def visibility
      VISIBILITIES[row.visibility]
    end

    def reblog?
      !reblog_of_id.nil?
    end

    def reblog
      @statuses[reblog_of_id]
    end

    def proper
      reblog? ? reblog : self
    end

    def quote
      return if row.quote_state.nil?

      @quote ||= Quote.new(QUOTE_STATES[row.quote_state], row.quote_legacy, row.quoted_account_id, row.quoted_status_id, @statuses[row.quoted_status_id])
    end

    def ordered_media_attachments
      @attachments.ordered_media_rows(self)
    end

    def preloadable_poll
      @attachments.poll_row(self)
    end
  end
end
