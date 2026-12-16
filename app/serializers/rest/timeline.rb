# frozen_string_literal: true

# Authenticated pages have a fixed expansion, not a client-defined include
# tree. Use the REST serializers for field policy and specialized payloads,
# and walk the page in wire order. In particular, do not move a quote check
# ahead of its author: it installs a new viewer relationship snapshot.
class REST::Timeline
  def initialize(viewer, relationships, **options)
    @options = options.merge(scope: viewer, scope_name: :current_user, relationships:, home_status_page: true)
  end

  def posts(statuses)
    statuses.map { |status| post(status) }
  end

  def notifications(page)
    result = { accounts: page.accounts.map { |author| account(author) } }
    if @options[:expand_accounts] == 'partial_avatars'
      result[:partial_accounts] = page.partial_accounts.map { |author| REST::PartialAccountSerializer.new(author, @options).attributes }
    end
    result[:statuses] = posts(page.statuses)
    result[:notification_groups] = page.notification_groups.map { |group| REST::NotificationGroupSerializer.new(group, @options).serializable_hash }
    result
  end

  private

  def post(status)
    serializer = REST::StatusSerializer.new(status, @options)
    result = serializer.attributes
    result[:filtered] = serializer.filtered.map { |item| REST::FilterResultSerializer.new(item, @options).serializable_hash }
    reblog = status.reblog
    result[:reblog] = reblog && post(reblog)
    if serializer.show_application?
      app = status.application
      result[:application] = app && REST::StatusSerializer::ApplicationSerializer.new(app, @options).attributes
    end
    result[:account] = account(status.account)
    result[:media_attachments] = status.ordered_media_attachments.map { |media| REST::MediaAttachmentSerializer.new(media, @options).attributes }
    result[:mentions] = serializer.ordered_mentions.map { |mention| REST::StatusSerializer::MentionSerializer.new(mention, @options).attributes }
    result[:tags] = status.tags.map { |tag| REST::StatusSerializer::TagSerializer.new(tag, @options).attributes }
    result[:emojis] = emojis(serializer.emojis)
    result[:tagged_collections] = serializer.tagged_collections.map { |collection| REST::CollectionSerializer.new(collection, @options).serializable_hash }
    quote = serializer.quote
    result[:quote] = quote && REST::QuoteSerializer.new(quote, @options).serializable_hash
    card = status.preview_card
    result[:card] = card && REST::PreviewCardSerializer.new(card, @options).serializable_hash
    poll = status.preloadable_poll
    result[:poll] = poll && REST::PollSerializer.new(poll, @options).serializable_hash
    result[:quote_approval] = serializer.quote_approval
    result
  end

  def account(author)
    return unless author

    serializer = REST::AccountSerializer.new(author, @options)
    result = serializer.attributes
    result[:moved] = account(serializer.moved_to_account) if serializer.moved_and_not_nested?
    result[:emojis] = emojis(serializer.emojis)
    result[:roles] = serializer.roles.map { |role| REST::AccountSerializer::RoleSerializer.new(role, @options).attributes } if author.local?
    result[:fields] = serializer.fields.map { |field| REST::AccountSerializer::FieldSerializer.new(field, @options).attributes }
    result
  end

  def emojis(items)
    items.map { |item| REST::CustomEmojiSerializer.new(item, @options).attributes }
  end
end
