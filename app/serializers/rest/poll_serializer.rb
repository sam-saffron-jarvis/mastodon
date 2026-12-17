# frozen_string_literal: true

class REST::PollSerializer < ActiveModel::Serializer
  # Please update `app/javascript/mastodon/api_types/polls.ts` when making changes to the attributes

  attributes :id, :expires_at, :expired,
             :multiple, :votes_count, :voters_count

  has_many :loaded_options, key: :options
  has_many :emojis, serializer: REST::CustomEmojiSerializer

  attribute :voted, if: :current_user?
  attribute :own_votes, if: :current_user?

  def id
    object.id.to_s
  end

  def expired
    object.expired?
  end

  def emojis
    source = poll_read_source || instance_options[:emoji_read_source] || instance_options[:home_render_reads]
    return CustomEmoji.from_text(object.options.join(' '), render_poll.domain, source:) if render_poll

    source ? object.emojis(source:) : object.emojis
  end

  def voted
    return object.account_id == current_user.account_id || render_poll.choices.any? if render_poll

    source = poll_read_source
    source ? object.voted?(current_user.account, source:) : object.voted?(current_user.account)
  end

  def own_votes
    # The unbatched pluck has no ORDER BY. Preserve its plan when more
    # than one choice exists, rather than exposing a different array order.
    return render_poll.choices if render_poll && render_poll.choices.size < 2

    source = poll_read_source
    # Do not pass nil: the standalone poll response overrides the no-keyword call.
    source ? object.own_votes(current_user.account, source:) : object.own_votes(current_user.account)
  end

  def current_user?
    !current_user.nil?
  end

  def poll_read_source
    instance_options[:poll_read_source]
  end

  def render_poll
    instance_options[:render_polls]&.[](object.id)
  end
  private :poll_read_source, :render_poll

  class OptionSerializer < ActiveModel::Serializer
    attributes :title, :votes_count
  end
end
