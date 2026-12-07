# frozen_string_literal: true

module NativeTimeline
  class Attachments
    include RoutingHelper

    EMPTY = [].freeze
    MEDIA_LIMIT = 4
    MEDIA_TYPES = %w(image gifv video unknown audio).freeze
    CARD_TYPES = %w(link photo video rich).freeze

    def self.enqueue(batch, status_ids, poll_ids, viewer_id)
      [batch.call(NativeTimelineAttachmentQueries::Media, status_ids: status_ids),
       batch.call(NativeTimelineAttachmentQueries::Cards, status_ids: status_ids),
       batch.call(NativeTimelineAttachmentQueries::Polls, poll_ids: poll_ids),
       (batch.call(NativeTimelineAttachmentQueries::PollVotes, poll_ids: poll_ids, viewer_id: viewer_id) if viewer_id)]
    end

    def initialize(results, viewer_id, html: Html.new)
      @viewer_id = viewer_id
      @poll_emoji_texts = {}
      @html = html
      @urls = Urls.instance
      media, cards, polls, votes = results
      @media = media.value
      @cards = cards.value
      @polls = polls.value
      @votes = votes&.value
    end

    # Stock plucks choices without ORDER BY. A batch may choose a different
    # plan and reorder multiple votes, so defer those pages to stock.
    def unordered_poll_votes?
      @votes&.each_value&.any? { |votes| votes.length > 1 }
    end

    def account_ids
      @cards.values.filter_map(&:author_account_id).uniq
    end

    def media_rows(status)
      @media.fetch(status.id, EMPTY)
    end

    def poll_row(status)
      @polls[status.poll_id]
    end

    def poll_emoji_text(row)
      @poll_emoji_texts[row.id] ||= row.options.join(' ')
    end

    def ordered_media_rows(status)
      rows = media_rows(status)
      return EMPTY if rows.empty?

      ids = status.ordered_media_attachment_ids
      ordered = if ids.nil?
                  rows.sort_by(&:id)
                else
                  by_id = rows.index_by(&:id)
                  ids.filter_map { |id| by_id[id] }
                end
      ordered.take(MEDIA_LIMIT)
    end

    def media(status)
      ordered_media_rows(status).map { |row| render_media(row) }
    end

    def card(status, accounts)
      row = @cards[status.id]
      return unless row

      result = {
        url: row.original_url.presence || row.url,
        title: row.title,
        description: row.description,
        language: row.language,
        type: CARD_TYPES[row.type],
        author_name: row.author_name,
        author_url: row.author_url,
        provider_name: row.provider_name,
        provider_url: row.provider_url,
        html: @html.oembed(row.html),
        width: row.width,
        height: row.height,
        image: card_image_url(row),
        image_description: row.image_description,
        embed_url: row.embed_url,
        blurhash: row.blurhash,
        published_at: row.published_at,
      }
      result[:missing_attribution] = row.unverified_author_account_id == @viewer_id if @viewer_id
      result[:authors] = card_authors(row, accounts)
      result
    end

    def poll(status, accounts)
      row = poll_row(status)
      return unless row

      expired = !row.expires_at.nil? && row.expires_at < Time.now.utc
      show_totals = expired || !row.hide_totals
      result = {
        id: row.id.to_s,
        expires_at: row.expires_at,
        expired: expired,
        multiple: row.multiple,
        votes_count: row.votes_count,
        voters_count: row.voters_count,
      }
      if @viewer_id
        own_votes = @votes.fetch(row.id, EMPTY).map(&:choice)
        result[:voted] = row.account_id == @viewer_id || !own_votes.empty?
        result[:own_votes] = own_votes
      end
      result[:options] = row.options.map.with_index do |title, index|
        { title: title, votes_count: show_totals ? (row.cached_tallies[index] || 0) : nil }
      end
      result[:emojis] = accounts.emojis(poll_emoji_text(row), row.domain)
      result
    end

    private

    def render_media(row)
      remote_url = row.remote_url.presence
      proxied = row.on_hold || (remote_url && row.file_file_name.blank?)
      {
        id: row.id.to_s,
        type: MEDIA_TYPES[row.type],
        url: media_original_url(row, proxied, remote_url),
        preview_url: media_preview_url(row, proxied, remote_url),
        remote_url: remote_url,
        preview_remote_url: row.thumbnail_remote_url.presence,
        text_url: (@urls.medium_url(row.shortcode) if remote_url.nil? && row.shortcode.present?),
        meta: row.file_meta,
        description: row.description,
        blurhash: row.blurhash,
      }
    end

    def media_original_url(row, proxied, remote_url)
      return if row.processing && row.processing != 2 # Only legacy nil or complete is processed.
      return @urls.media_proxy_url(row.id, :original) if proxied

      media_file_url(row, :original, remote_url)
    end

    def media_preview_url(row, proxied, remote_url)
      return @urls.media_proxy_url(row.id, :small) if proxied

      if row.thumbnail_file_name.present?
        return Assets.attachment_url(
          collection: :media_attachments, attachment: :thumbnail, id: row.id,
          filename: row.thumbnail_file_name, storage_schema_version: row.thumbnail_storage_schema_version, local: remote_url.nil?
        )
      end

      case row.file_content_type
      when 'image/jpeg', 'image/png', 'image/webp'
        media_file_url(row, :small, remote_url)
      when 'image/gif', 'video/webm', 'video/mp4', 'video/quicktime', 'video/ogg'
        media_file_url(row, :small, remote_url, format: 'png')
      end
    end

    def media_file_url(row, style, remote_url, format: nil)
      Assets.attachment_url(
        collection: :media_attachments, attachment: :file, id: row.id,
        filename: row.file_file_name, storage_schema_version: row.file_storage_schema_version, local: remote_url.nil?,
        style: style, format: format
      )
    end

    def card_image_url(row)
      return if row.image_file_name.blank?

      Assets.attachment_url(
        collection: :preview_cards, attachment: :image, id: row.id,
        filename: row.image_file_name, storage_schema_version: row.image_storage_schema_version, local: false
      )
    end

    def card_authors(row, accounts)
      return [] if row.author_name.blank? && row.author_url.blank? && row.author_account_id.nil?

      [{ name: row.author_name, url: row.author_url, account: row.author_account_id && accounts.render(row.author_account_id) }]
    end
  end
end
