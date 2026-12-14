# frozen_string_literal: true

module Status::SearchConcern
  def searchable_by
    @searchable_by ||= begin
      ids = []

      ids << account_id if local?

      ids += local_mentioned_ids
      ids += has_attribute?(:local_favouriter_ids) ? self[:local_favouriter_ids] : FavouriteRepository.local_account_ids(id)
      ids += local_reblogged_ids
      ids += has_attribute?(:local_bookmarker_ids) ? self[:local_bookmarker_ids] : BookmarkRepository.local_account_ids(id)
      if has_attribute?(:local_poll_voter_ids)
        ids += self[:local_poll_voter_ids]
      elsif preloadable_poll.present?
        ids += PollVoteRepository.run(PollVoteQueries::LocalVoterIds, poll_id: preloadable_poll.id)
      end

      ids.uniq
    end
  end

  def searchable_text
    [
      spoiler_text,
      FormattingHelper.extract_status_plain_text(self),
      preloadable_poll&.options&.join("\n\n"),
      ordered_media_attachments.map(&:description).join("\n\n"),
    ].compact.join("\n\n")
  end

  def searchable_properties
    [].tap do |properties|
      properties << 'image' if ordered_media_attachments.any?(&:image?)
      properties << 'video' if ordered_media_attachments.any?(&:video?)
      properties << 'audio' if ordered_media_attachments.any?(&:audio?)
      properties << 'media' if with_media?
      properties << 'poll' if with_poll?
      properties << 'link' if with_preview_card?
      properties << 'embed' if preview_card&.video?
      properties << 'sensitive' if sensitive?
      properties << 'reply' if reply?
      properties << 'quote' if with_quote?
    end
  end

  private

  def local_mentioned_ids
    active_mentions.filter_map { |mention| mention.account&.local? ? mention.account_id : nil }
  end

  def local_reblogged_ids
    reblogs.filter_map { |status| status.account&.local? ? status.account_id : nil }
  end
end
