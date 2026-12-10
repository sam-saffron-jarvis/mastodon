# frozen_string_literal: true

class REST::AnnouncementSerializer < ActiveModel::Serializer
  include FormattingHelper

  attributes :id, :content, :starts_at, :ends_at, :all_day,
             :published_at, :updated_at, :reactions_allowed

  attribute :read, if: :current_user?

  has_many :mentions
  has_many :statuses, serializer: REST::StatusSerializer
  has_many :tags, serializer: REST::StatusSerializer::TagSerializer
  has_many :emojis, serializer: REST::CustomEmojiSerializer
  has_many :reactions, serializer: REST::ReactionSerializer

  def current_user?
    !current_user.nil?
  end

  def id
    object.id.to_s
  end

  def read
    muted_ids = instance_options[:announcement_muted_ids]
    return muted_ids.include?(object.id) if muted_ids

    AnnouncementMutes.muted?(account_id: current_user.account_id, announcement_id: object.id, source: instance_options[:announcement_read_source])
  end

  def content
    linkify(object.text)
  end

  def reactions
    batched_reactions = instance_options[:announcement_reactions]
    return batched_reactions.fetch(object.id, []) if batched_reactions

    # AMS visits the association twice while rendering. Stock reused the
    # request's AR query cache; qsql does not use that cache.
    @reactions ||= object.reactions(current_user&.account, source: instance_options[:announcement_read_source])
  end

  class AccountSerializer < ActiveModel::Serializer
    attributes :id, :username, :url, :acct

    def id
      object.id.to_s
    end

    def username
      object.pretty_username
    end

    def url
      ActivityPub::TagManager.instance.url_for(object)
    end

    def acct
      object.pretty_acct
    end
  end
end
