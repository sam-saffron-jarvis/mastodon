# frozen_string_literal: true

# Timeline pages have a fixed expansion, not a client-defined include
# tree. Use the REST serializers for field policy and specialized payloads,
# and walk the page in wire order. In particular, do not move a quote check
# ahead of its author: it installs a new viewer relationship snapshot.
class REST::Timeline
  def self.saved_posts(entries, viewer)
    render_rows(entries.map(&:status), viewer, individual_posts: false)
  end

  def self.render_rows(rows, viewer, individual_posts:)
    posts = HomeStatusPage.project(rows, render_media: true)
    HomeStatusPage.preload_quote_targets(posts)
    relationships = StatusRelationshipsPresenter.new(posts, viewer&.account_id, batch_flags: true, individual_posts:)
    HomeStatusPage.preload_render_quote_accounts(posts, render_media: true)
    render_posts(posts, viewer, relationships)
  end

  def self.render_posts(posts, viewer, relationships)
    reads = HomeStatusRenderReads::Page.new
    reads.preload!(posts, viewer, everyone_role: true)
    page = new(viewer, relationships, home_render_media: true, home_render_reads: reads)
    ActiveSupport::JSON.encode(page.posts(posts), escape: false)
  end

  def initialize(viewer, relationships, **options)
    @options = options.merge(scope: viewer, scope_name: :current_user, relationships:, home_status_page: true)
  end

  def posts(statuses)
    prepare_follow_reads(statuses)
    statuses.map { |status| post(status) }
  end

  # Direct typed pages constructed outside the Home renderer still share one
  # viewer follow snapshot for the whole page instead of one EXISTS per row.
  def prepare_follow_reads(statuses)
    return if @options[:home_render_reads] || !@options[:home_render_media]

    source = @options[:follow_read_source] || @options[:emoji_read_source]
    return unless source.nil? || source.equal?(HomeStatusRenderReads)

    page = HomeStatusRenderReads::Page.new
    page.preload!(statuses, @options[:scope])
    @options[:follow_read_source] = page
  end

  def notifications(page)
    result = { accounts: page.accounts.map { |author| account(author) } }
    if @options[:expand_accounts] == 'partial_avatars'
      result[:partial_accounts] = page.partial_accounts.map { |author| REST::PartialAccountSerializer.new(author, @options).attributes }
    end
    result[:statuses] = posts(page.statuses)
    result[:notification_groups] = page.notification_groups.map { |group| notification(group) }
    result
  end

  private

  def notification(group)
    serializer = REST::NotificationGroupSerializer.new(group, @options)
    return serializer.attributes if serializer.status_type? || %i(follow follow_request).include?(group.type)

    serializer.serializable_hash
  end

  def post(status, shallow: false)
    serializer = REST::StatusSerializer.new(status, @options)
    result = serializer.attributes
    result[:filtered] = serializer.filtered.map { |item| REST::FilterResultSerializer.new(item, @options).serializable_hash } if serializer.current_user?
    reblog = status.reblog
    result[:reblog] = reblog && post(reblog)
    if serializer.show_application?
      app = status.application
      result[:application] = app && REST::StatusSerializer::ApplicationSerializer.new(app).attributes
    end
    result[:account] = account(status.account)
    result[:media_attachments] = status.ordered_media_attachments.map { |media| REST::MediaAttachmentSerializer.new(media).attributes }
    result[:mentions] = serializer.ordered_mentions.map { |mention| REST::StatusSerializer::MentionSerializer.new(mention).attributes }
    result[:tags] = status.tags.map { |tag| REST::StatusSerializer::TagSerializer.new(tag).attributes }
    result[:emojis] = emojis(serializer.emojis)
    result[:tagged_collections] = serializer.tagged_collections.map { |collection| REST::CollectionSerializer.new(collection, @options).serializable_hash }
    result[:quote] = quote(serializer.quote, shallow:)
    result[:card] = card(status.preview_card)
    poll = status.preloadable_poll
    result[:poll] = poll && REST::PollSerializer.new(poll, @options).serializable_hash
    result[:quote_approval] = serializer.quote_approval
    result
  end

  # The full quote serializer checks visibility and only then batches body
  # reads. A second-level quote exposes at most a state and an authorized ID.
  def quote(item, shallow:)
    return unless item
    return REST::ShallowQuoteSerializer.new(item, @options).attributes if shallow

    serializer = REST::QuoteSerializer.new(item, @options)
    result = serializer.attributes
    target = serializer.quoted_status
    result[:quoted_status] = target && post(target, shallow: true)
    result
  end

  def card(item)
    return unless item
    return REST::PreviewCardSerializer.new(item, @options).serializable_hash unless item.is_a?(TimelineCard)

    item.render(@options[:scope]&.account_id, @html ||= NativeTimeline::Html.new) { |author| account(author) }
  end

  def account(author)
    return unless author

    serializer = REST::AccountSerializer.new(author, @options)
    result = serializer.attributes
    result[:moved] = account(serializer.moved_to_account) if serializer.moved_and_not_nested?
    result[:emojis] = emojis(serializer.emojis)
    result[:roles] = serializer.roles.map { |role| REST::AccountSerializer::RoleSerializer.new(role).attributes } if author.local?
    result[:fields] = serializer.fields.map { |field| REST::AccountSerializer::FieldSerializer.new(field).attributes }
    result
  end

  def emojis(items)
    items.map { |item| REST::CustomEmojiSerializer.new(item).attributes }
  end
end
