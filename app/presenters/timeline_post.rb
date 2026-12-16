# frozen_string_literal: true

# One selected status and its render payload. No mutable Status, baselines,
# callbacks or lazy association lookups. Quote targets still go through the
# normal visibility policy before their bodies can be loaded.
class TimelinePost
  def self.model_name = Status.model_name

  Application = Data.define(:name, :website) do
    def self.model_name = Doorkeeper::Application.model_name
    alias read_attribute_for_serialization public_send
  end

  Mention = Data.define(:id, :account_id, :account) do
    def self.model_name = ::Mention.model_name
  end

  Tag = Data.define(:name) do
    def self.model_name = ::Tag.model_name
    alias read_attribute_for_serialization public_send
    alias to_param name
  end

  alias read_attribute_for_serialization public_send
  delegate :id, :account_id, :in_reply_to_id, :in_reply_to_account_id, :reblog_of_id,
           :conversation_id, :created_at, :edited_at, :sensitive, :language, :text,
           :spoiler_text, :uri, :url, to: :@row
  delegate :replies_count, :reblogs_count, :favourites_count, :quotes_count, to: :@payload
  attr_reader :account, :active_mentions, :reblog, :quote, :preloadable_poll, :media_attachments, :preview_card

  def initialize(row, payload, authors, render_media:, reblog: nil)
    @row = row
    @payload = payload
    @account = authors[account_id]
    @reblog = reblog
    @active_mentions = Array(payload.mentions).map do |m|
      Mention.new(m.fetch('id'), m.fetch('account_id'), authors[m.fetch('account_id')])
    end
    @quote = Quote.instantiate(payload.quote).preload_status(self) if payload.quote
    @preloadable_poll = Poll.instantiate(payload.poll) if payload.poll
    # The attachment and kept flag come from the same status_id in the
    # payload statement. Replica pages refresh both owners before rendering.
    @media_attachments = Array(payload.attachments).map do |media|
      item = MediaAttachment.instantiate(media)
      if render_media
        item.preload_account(authors[item.account_id])
        item.preload_status(payload.media_status_kept ? self : nil)
      end
      item
    end
    if payload.card
      @preview_card = PreviewCard.instantiate(payload.card)
      @preview_card.original_url = payload.card_link['url']
      @preview_card.preload_author_account(authors[@preview_card.author_account_id])
    end
  end

  def application
    app = @payload.application
    Application.new(app.fetch('name'), app['website']) if app
  end

  def tags
    Array(@payload.tags).map { |tag| Tag.new(::Tag.normalize_value_for(:name, tag.fetch('name'))) }
  end

  def tagged_objects
    Array(@payload.tagged_objects).map { |data| HomeStatusPage.build_tagged_object(self, data) }
  end

  def local? = @row.local || uri.nil?
  def object_type = (in_reply_to_id || @row.reply) ? :comment : :note
  def to_param = id.to_s
  def reblog? = !reblog_of_id.nil?
  def proper = reblog? ? reblog : self
  def discarded? = !@row.deleted_at.nil?

  def visibility
    Status::VISIBILITIES[@row.visibility] if @row.visibility && @row.visibility >= 0
  end

  def limited_visibility? = visibility == 'limited'
  def untrusted_reblogs_count = local? ? nil : @payload.untrusted_reblogs_count
  def untrusted_favourites_count = local? ? nil : @payload.untrusted_favourites_count
  def ordered_media_attachments = StatusContent.ordered_media(media_attachments, @row.ordered_media_attachment_ids)
  def searchable_text = StatusContent.searchable_text(self)
  def emojis(source: nil) = @emojis ||= StatusContent.emojis(self, source:)

  def quote_policy_as_keys(kind)
    quote_policy.public_send(kind).as_keys
  end

  def quote_policy_for_account(viewer, follow_source: nil)
    Quotes::Approval.for_account(self, viewer, quote_policy, follow_source:)
  end

  private

  def quote_policy
    @quote_policy ||= InteractionPolicy.new(@row.quote_approval_policy || 0)
  end
end
