# frozen_string_literal: true

# Same content rules for a page row, a post being edited and the search index.
module StatusContent
  def self.ordered_media(attachments, order_ids)
    if order_ids.nil?
      attachments.sort_by(&:id)
    else
      by_id = attachments.index_by(&:id)
      order_ids.filter_map { |id| by_id[id] }
    end.take(Status::MEDIA_ATTACHMENTS_LIMIT)
  end

  def self.emojis(status, source:)
    fields = [status.spoiler_text, status.text]
    poll = status.preloadable_poll
    fields.concat(poll.options) if poll
    CustomEmoji.from_text(fields.join(' '), status.account.domain, source:)
  end

  def self.searchable_text(status)
    [
      status.spoiler_text,
      FormattingHelper.extract_status_plain_text(status),
      status.preloadable_poll&.options&.join("\n\n"),
      status.ordered_media_attachments.map(&:description).join("\n\n"),
    ].compact.join("\n\n")
  end
end
