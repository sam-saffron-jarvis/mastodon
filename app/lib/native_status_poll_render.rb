# frozen_string_literal: true

# Installed only on the result of the standalone API poll writer, for this
# response. Keep each read at the stock call site: filtering or serialization
# can be the first poll reader, and votes and cache misses are observed later.
module NativeStatusPollRender
  def self.attach(status)
    status.extend(StatusReads)
  end

  def self.with(connection_owner:, &block)
    result = HomeTimelineDatabase.read_status_creation(connection_owner) { |db| [block.call(db)] }
    result ? result.first : Qsql.source.with(connection_owner:, &block)
  end

  def self.unloaded?(association)
    model = association.klass
    !association.loaded? && association.target.nil? && !model.current_scope && !model.default_scopes?
  end

  module EmojiReads
    def emojis(source: NativeStatusPollRender)
      super(source:)
    end
  end

  module StatusReads
    include EmojiReads

    def preloadable_poll
      association = association(:preloadable_poll)
      return super unless poll_id && NativeStatusPollRender.unloaded?(association)

      # Do not share the INSERT result or the autosaved poll used to schedule
      # expiry. This is the independent belongs_to read by poll_id.
      result = HomeTimelineDatabase.read_status_creation(Poll) do |db|
        [NativeStatusCreationQueries::RenderPoll.call(db, poll_id:)]
      end
      return super unless result

      row = result.first
      if row
        poll = Poll.instantiate(row.to_h.stringify_keys)
        poll.extend(PollReads) if poll.status_id == id && poll.account_id == account_id
      end
      association.target = poll
    end
  end

  module PollReads
    include EmojiReads

    def own_votes(account)
      return super unless account.id == account_id

      # Author serialization still reads observed choices, even though voted?
      # can answer true without looking at the votes table.
      super(account, source: NativeStatusPollRender)
    end

    private

    def emoji_domain
      # The render poll has its own account association. Observe the domain at
      # the emoji read rather than borrowing the status author's earlier row.
      return super unless NativeStatusPollRender.unloaded?(association(:account))

      row = HomeTimelineDatabase.read_status_creation(Account) do |db|
        NativeStatusCreationQueries::RenderPollAccount.call(db, account_id:)
      end
      row ? row.domain : super
    end
  end
end
