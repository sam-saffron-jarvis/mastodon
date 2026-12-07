# frozen_string_literal: true

module NativeTimeline
  class Renderer
    include FormattingHelper
    include RoutingHelper

    def self.emoji_text(status, attachments)
      [status.spoiler_text, status.text, *attachments.poll_text(status)].join(' ')
    end

    def initialize(viewer_id, accounts, attachments, relationships, tags)
      @viewer_id = viewer_id
      @accounts = accounts
      @attachments = attachments
      @relationships = relationships
      @tags = tags
      @tag_manager = ActivityPub::TagManager.instance
    end

    def status_json(status, shallow: false)
      row = status.row
      account = status.account
      own_post = @viewer_id == status.account_id
      result = {
        id: status.id.to_s,
        created_at: row.created_at,
        in_reply_to_id: row.in_reply_to_id&.to_s,
        in_reply_to_account_id: row.in_reply_to_account_id&.to_s,
        sensitive: own_post ? row.sensitive : (account.sensitized? || row.sensitive),
        spoiler_text: row.spoiler_text,
        visibility: status.visibility == 'limited' ? 'private' : status.visibility,
        language: row.language,
        uri: @tag_manager.uri_for(status),
        url: @tag_manager.url_for(status),
        replies_count: row.replies_count || 0,
        reblogs_count: (!status.local? && row.untrusted_reblogs_count) || row.reblogs_count || 0,
        favourites_count: (!status.local? && row.untrusted_favourites_count) || row.favourites_count || 0,
        quotes_count: row.quotes_count || 0,
        edited_at: row.edited_at,
      }
      if @viewer_id
        result[:favourited] = @relationships.favourited?(status)
        result[:reblogged] = @relationships.reblogged?(status)
        result[:muted] = @relationships.muted?(status)
        result[:bookmarked] = @relationships.bookmarked?(status)
        result[:pinned] = @relationships.pinned?(status) if @relationships.pinnable?(status)
      end
      result[:content] = status_content_format(status)
      result[:filtered] = @relationships.filtered(status) if @viewer_id
      result[:reblog] = status.reblog && status_json(status.reblog)
      if own_post || account.user_shows_application?
        result[:application] = row.application_name && { name: row.application_name, website: row.application_website.presence }
      end
      result[:account] = @accounts.render(status.account_id)
      result[:media_attachments] = @attachments.media(status)
      result[:mentions] = status.active_mentions.map { |mention| mention_json(mention) }
      result[:tags] = @tags.fetch(status.id, []).map { |tag| { name: tag.name, url: tag_url(tag.name) } }
      result[:emojis] = @accounts.emojis(self.class.emoji_text(status, @attachments), account.domain)
      result[:tagged_collections] = []
      result[:quote] = quote_json(status.quote, shallow: shallow)
      result[:card] = @attachments.card(status, @accounts)
      result[:poll] = @attachments.poll(status, @accounts)
      result[:quote_approval] = @relationships.quote_approval(status)
      result
    end

    private

    def quote_json(quote, shallow:)
      return unless quote&.acceptable?

      target = quote.quoted_status
      state = @relationships.quote_state(quote, target)
      visible = @relationships.quoted_status_visible?(quote, target)
      if shallow
        { state: state, quoted_status_id: visible ? target.id.to_s : nil }
      else
        { state: state, quoted_status: visible ? status_json(target, shallow: true) : nil }
      end
    end

    def mention_json(mention)
      account = mention.account
      { id: mention.account_id.to_s, username: account.pretty_username, url: @tag_manager.url_for(account), acct: account.pretty_acct }
    end
  end
end
