# frozen_string_literal: true

class ActivityPub::ProcessStatusUpdateService < BaseService
  include JsonLdHelper
  include Redisable
  include Lockable

  CRAWL_DELAY = 1.minute
  PROCESSING_DELAY = (30.seconds)..(10.minutes)

  def call(status, activity_json, object_json, request_id: nil, forwardable_json: nil)
    raise ArgumentError, 'Status has unsaved changes' if status.changed?

    @activity_json             = activity_json
    @forwardable_json          = forwardable_json
    @json                      = object_json
    @status_parser             = ActivityPub::Parser::StatusParser.new(@json, followers_collection: status.account.followers_url, following_collection: status.account.following_url, actor_uri: ActivityPub::TagManager.instance.uri_for(status.account))
    @uri                       = @status_parser.uri
    @status                    = status
    @account                   = status.account
    @media_attachments_changed = false
    @poll_changed              = false
    @quote_changed             = false
    @request_id                = request_id
    @quote                     = nil
    @next_media_attachments    = []
    @next_links                = []
    @media_download_flags      = {}

    return @status if !expected_type? || already_updated_more_recently?

    if @status_parser.edited_at.present? && (@status.edited_at.nil? || @status_parser.edited_at > @status.edited_at)
      handle_explicit_update!
    elsif @status.edited_at.present? && (@status_parser.edited_at.nil? || @status_parser.edited_at < @status.edited_at)
      # This is an older update, reject it
      return @status
    else
      handle_implicit_update!
    end

    @status
  end

  private

  def handle_explicit_update!
    last_edit_date = @status.edited_at.presence || @status.created_at

    # Only allow processing one create/update per status at a time
    with_redis_lock("create:#{@uri}") do
      Status.transaction do
        record_previous_edit!
        update_media_attachments!
        update_interaction_policies!
        update_poll!
        update_immediate_attributes!
        update_metadata!
        update_counts!
        create_edits!
      end

      fetch_and_verify_quote!(@quote, @quote_approval_uri, @status_parser.quote_uri) if @quote.present?
      download_media_files!
      queue_poll_notifications!

      next unless significant_changes?

      reset_preview_card!
      broadcast_updates!
    end

    forward_activity! if significant_changes? && @status_parser.edited_at > last_edit_date
  end

  def handle_implicit_update!
    quote = @status.quote
    previous_quote_state = quote&.state

    with_redis_lock("create:#{@uri}") do
      update_interaction_policies!
      update_poll!(allow_significant_changes: false)
      queue_poll_notifications!
      update_quote_approval!
      update_counts!
    end

    broadcast_updates! if quote.present? && @status.quote&.state != previous_quote_state
  end

  def update_interaction_policies!
    @status.update(quote_approval_policy: @status_parser.quote_policy)
  end

  def update_media_attachments!
    previous_media_attachments     = @status.media_attachments.to_a
    previous_media_attachments_ids = @status.ordered_media_attachment_ids || previous_media_attachments.map(&:id)

    as_array(@json['attachment']).each do |attachment|
      if attachment['href'].present?
        preview_card_parser = ActivityPub::Parser::PreviewCardParser.new(attachment)
        @next_links << preview_card_parser.url if preview_card_parser.url.present?
        next
      end

      media_attachment_parser = ActivityPub::Parser::MediaAttachmentParser.new(attachment)

      next if media_attachment_parser.remote_url.blank? || @next_media_attachments.size >= Status::MEDIA_ATTACHMENTS_LIMIT

      begin
        media_attachment = previous_media_attachments.find { |previous_media_attachment| previous_media_attachment.remote_url == media_attachment_parser.remote_url }
        was_persisted = media_attachment&.persisted? || false
        previous_remote_url = media_attachment.remote_url if was_persisted
        previous_thumbnail_remote_url = media_attachment.thumbnail_remote_url if was_persisted
        media_attachment ||= MediaAttachment.new(account: @account, remote_url: media_attachment_parser.remote_url)

        # If a previously existing media attachment was significantly updated, mark
        # media attachments as changed even if none were added or removed
        @media_attachments_changed = true if media_attachment_parser.significantly_changes?(media_attachment)

        media_attachment.description          = media_attachment_parser.description
        media_attachment.focus                = media_attachment_parser.focus
        media_attachment.thumbnail_remote_url = media_attachment_parser.thumbnail_remote_url
        media_attachment.blurhash             = media_attachment_parser.blurhash
        media_attachment.status_id            = @status.id
        media_attachment.skip_download        = unsupported_media_type?(media_attachment_parser.file_content_type) || skip_download?
        media_attachment.save!
        @media_download_flags[media_attachment.__id__] = {
          remote_url: !was_persisted || previous_remote_url != media_attachment.remote_url,
          thumbnail_remote_url: !was_persisted ? media_attachment.thumbnail_remote_url.present? : previous_thumbnail_remote_url != media_attachment.thumbnail_remote_url,
        }

        @next_media_attachments << media_attachment
      rescue Addressable::URI::InvalidURIError => e
        Rails.logger.debug { "Invalid URL in attachment: #{e}" }
      end
    end

    @status.ordered_media_attachment_ids = @next_media_attachments.map(&:id)

    @media_attachments_changed = true if @status.ordered_media_attachment_ids != previous_media_attachments_ids

    @status.reset_media_attachments if @media_attachments_changed
  end

  def download_media_files!
    @next_media_attachments.each do |media_attachment|
      next if media_attachment.skip_download

      download_flags = @media_download_flags[media_attachment.__id__] || {}
      media_attachment.download_file! if download_flags[:remote_url]
      media_attachment.download_thumbnail! if download_flags[:thumbnail_remote_url]
      media_attachment.save
    rescue Mastodon::UnexpectedResponseError, *Mastodon::HTTP_CONNECTION_ERRORS
      RedownloadMediaWorker.perform_in(rand(PROCESSING_DELAY), media_attachment.id)
    rescue Seahorse::Client::NetworkingError => e
      Rails.logger.warn "Error storing media attachment: #{e}"
    end

    @status.reset_media_attachments
  end

  def update_poll!(allow_significant_changes: true)
    previous_poll        = @status.preloadable_poll
    @previous_expires_at = previous_poll&.expires_at
    poll_parser          = ActivityPub::Parser::PollParser.new(@json)

    if poll_parser.valid?
      poll = previous_poll || Poll.new(account: @account, status: @status)

      # If for some reasons the options were changed, it invalidates all previous
      # votes, so we need to remove them
      @poll_changed = true if poll_parser.significantly_changes?(poll)
      return if @poll_changed && !allow_significant_changes

      poll.last_fetched_at = Time.now.utc
      poll.options         = poll_parser.options
      poll.multiple        = poll_parser.multiple
      poll.expires_at      = poll_parser.expires_at
      poll.voters_count    = poll_parser.voters_count
      poll.cached_tallies  = poll_parser.cached_tallies
      poll.reset_votes! if @poll_changed
      poll.save!

      @status.poll_id = poll.id
      @status.preload_poll(poll)
    elsif previous_poll.present?
      return unless allow_significant_changes

      previous_poll.destroy
      @poll_changed = true
      @status.poll_id = nil
      @status.preload_poll(nil)
    end
  end

  def update_immediate_attributes!
    previous_text         = @status.text
    previous_spoiler_text = @status.spoiler_text

    @status.text         = @status_parser.processed_text
    @status.spoiler_text = @status_parser.processed_spoiler_text
    @status.sensitive    = @account.sensitized? || @status_parser.sensitive || false
    @status.language     = @status_parser.language

    @significant_changes = text_significantly_changed?(previous_text, @status.text) || spoiler_text_changed?(previous_spoiler_text, @status.spoiler_text) || @media_attachments_changed || @poll_changed || @quote_changed

    @status.edited_at = @status_parser.edited_at if significant_changes?

    @status.save!
  end

  def update_metadata!
    @raw_tags = []
    @raw_mentions = []
    @raw_tagged_objects = []
    @raw_emojis = []

    as_array(@json['tag']).each do |tag|
      if equals_or_includes?(tag['type'], 'Hashtag')
        @raw_tags << tag['name'] if tag['name'].present?
      elsif equals_or_includes?(tag['type'], 'Mention')
        @raw_mentions << tag['href'] if tag['href'].present?
      elsif equals_or_includes?(tag['type'], 'Emoji')
        @raw_emojis << tag
      elsif equals_or_includes?(tag['type'], 'FeaturedCollection')
        @raw_tagged_objects << tag if tag['id']
      end
    end

    update_tags!
    update_tagged_objects!
    update_mentions!
    update_emojis!
    update_quote!
  end

  def update_tags!
    previous_tags = @status.tags.to_a
    current_tags = @status.tags = @raw_tags.flat_map do |tag|
      hashtag = Tag.find_or_create_by({ name: Tag.normalize_value_for(:name, tag), display_name: tag })
      hashtag.persisted? ? [hashtag] : []
    rescue Mastodon::Persistence::RecordInvalid
      []
    end.uniq

    return unless @status.distributable?

    added_tags = current_tags - previous_tags

    FeaturedTags.increment_for(@account, added_tags.pluck(:id), @status.created_at) unless added_tags.empty?

    removed_tags = previous_tags - current_tags

    unless removed_tags.empty?
      FeaturedTags.for_tag_ids(@account, removed_tags.pluck(:id)).each do |featured_tag|
        FeaturedTags.decrement(featured_tag, @status)
      end
    end
  end

  def update_tagged_objects!
    unresolved_tagged_objects = []

    current_tagged_objects = @raw_tagged_objects.filter_map do |tagged_object|
      url = tagged_object['id']

      # TODO: We probably want to resolve unknown objects at authoring time
      collection = ActivityPub::TagManager.instance.uri_to_resource(url, Collection)
      collection ||= ActivityPub::FetchRemoteFeaturedCollectionService.new.call(url, request_id: @request_id)

      collection
    rescue Mastodon::UnexpectedResponseError, *Mastodon::HTTP_CONNECTION_ERRORS
      # Since previous tagged objects are about already-known collections,
      # they don't try to resolve again and won't fall into this case.
      # In other words, this failure case is only for new collections and can safely be retried later
      unresolved_tagged_objects << url
      nil
    end

    # Any previously-unresolved URI would be resolved here
    existing_tagged_objects = @status.tagged_objects
    existing_by_uri = existing_tagged_objects.index_by(&:uri)
    kept_tagged_objects = []
    seen_uris = {}

    current_tagged_objects.uniq.each do |object|
      uri = ActivityPub::TagManager.instance.uri_for(object)
      next if seen_uris[uri]

      seen_uris[uri] = true
      attrs = { object_type: object.class.name, object_id: object.id, uri: uri, ap_type: 'FeaturedCollection' }

      if (tagged_object = existing_by_uri[uri])
        tagged_object.assign_attributes(attrs)
        tagged_object.save!
        kept_tagged_objects << tagged_object
      else
        tagged_object = TaggedObject.new(status_id: @status.id, **attrs)
        tagged_object.save!
        kept_tagged_objects << tagged_object
      end
    end

    # Remove unused links
    existing_tagged_objects.each do |tagged_object|
      tagged_object.destroy unless seen_uris[tagged_object.uri]
    end

    @status.preload_tagged_objects(kept_tagged_objects)

    # Queue unresolved collections for later
    unresolved_tagged_objects.uniq.each do |uri|
      TaggedCollectionResolveWorker.perform_in(rand(PROCESSING_DELAY), @status.id, uri, { 'request_id' => @request_id })
    end
  end

  def update_mentions!
    unresolved_mentions = []

    currently_mentioned_account_ids = @raw_mentions.filter_map do |href|
      next if href.blank?

      account   = ActivityPub::TagManager.instance.uri_to_resource(href, Account)
      account ||= ActivityPub::FetchRemoteAccountService.new.call(href, request_id: @request_id)

      account&.id
    rescue Mastodon::UnexpectedResponseError, *Mastodon::HTTP_CONNECTION_ERRORS
      # Since previous mentions are about already-known accounts,
      # they don't try to resolve again and won't fall into this case.
      # In other words, this failure case is only for new mentions and won't
      # affect `removed_mentions` so they can safely be retried asynchronously
      unresolved_mentions << href
      nil
    end

    current_account_ids = currently_mentioned_account_ids.compact.uniq
    existing_mentions = @status.mentions
    mentions_by_account_id = existing_mentions.index_by(&:account_id)
    updated_mentions = existing_mentions.dup

    current_account_ids.each do |account_id|
      if (mention = mentions_by_account_id[account_id])
        next unless mention.silent?

        mention.silent = false
        mention.save!
      else
        mention = Mention.new(status_id: @status.id, account_id: account_id, silent: false)
        mention.save!
        updated_mentions << mention
      end
    end

    # If previous mentions are no longer contained in the text, convert them
    # to silent mentions, since withdrawing access from someone who already
    # received a notification might be more confusing
    existing_mentions.each do |mention|
      next if current_account_ids.include?(mention.account_id) || mention.silent?

      mention.silent = true
      mention.save!
    end

    @status.preload_mentions(updated_mentions)
    @status.preload_active_mentions(updated_mentions.reject(&:silent?))

    # Queue unresolved mentions for later
    unresolved_mentions.uniq.each do |uri|
      MentionResolveWorker.perform_in(rand(PROCESSING_DELAY), @status.id, uri, { 'request_id' => @request_id })
    end
  end

  def update_emojis!
    return if skip_download?

    @raw_emojis.each do |raw_emoji|
      custom_emoji_parser = ActivityPub::Parser::CustomEmojiParser.new(raw_emoji)

      next if custom_emoji_parser.shortcode.blank? || custom_emoji_parser.image_remote_url.blank?

      emoji = CustomEmoji.find_by(shortcode: custom_emoji_parser.shortcode, domain: @account.domain)

      next unless emoji.nil? || custom_emoji_parser.image_remote_url != emoji.image_remote_url || (custom_emoji_parser.updated_at && custom_emoji_parser.updated_at >= emoji.updated_at)

      begin
        emoji ||= CustomEmoji.new(domain: @account.domain, shortcode: custom_emoji_parser.shortcode, uri: custom_emoji_parser.uri)
        emoji.image_remote_url = custom_emoji_parser.image_remote_url
        emoji.download_image!
        emoji.save
      rescue Seahorse::Client::NetworkingError => e
        Rails.logger.warn "Error storing emoji: #{e}"
      end
    end
  end

  # This method is only concerned with approval and skips other meaningful changes,
  # as it is used instead of `update_quote!` in implicit updates
  def update_quote_approval!
    quote_uri = @status_parser.quote_uri
    return unless quote_uri.present? && @status.quote.present?

    quote = @status.quote
    return if quote.quoted_status.present? && (ActivityPub::TagManager.instance.uri_for(quote.quoted_status) != quote_uri || quote.quoted_status.local?)

    approval_uri = @status_parser.quote_approval_uri
    approval_uri = nil if unsupported_uri_scheme?(approval_uri) || TagManager.instance.local_url?(approval_uri)

    quote.update(approval_uri: nil, state: :pending, legacy: @status_parser.legacy_quote?) if quote.approval_uri.present? && quote.approval_uri != @status_parser.quote_approval_uri

    fetch_and_verify_quote!(quote, approval_uri, quote_uri)
  end

  def update_quote!
    quote_uri = @status_parser.quote_uri

    if @status_parser.quote?
      approval_uri = @status_parser.quote_approval_uri
      approval_uri = nil if unsupported_uri_scheme?(approval_uri) || TagManager.instance.local_url?(approval_uri)

      if @status.quote.present?
        # If the quoted post has changed, discard the old object and create a new one
        if @status.quote.quoted_status.present? && ActivityPub::TagManager.instance.uri_for(@status.quote.quoted_status) != quote_uri
          # Revoke the quote while we get a chance… maybe this should be a `before_destroy` hook?
          RevokeQuoteService.new.call(@status.quote) if @status.quote.quoted_account&.local? && @status.quote.accepted?
          @status.quote.destroy
          @status.preload_quote(nil)
          quote = Quote.create(status: @status, approval_uri: nil, legacy: @status_parser.legacy_quote?, state: @status_parser.deleted_quote? ? :deleted : :pending)
          @quote_changed = true
        else
          quote = @status.quote
          quote.update(approval_uri: nil, state: :pending, legacy: @status_parser.legacy_quote?) if quote.approval_uri.present? && quote.approval_uri != approval_uri
        end
      else
        quote = Quote.create(status: @status, approval_uri: nil, legacy: @status_parser.legacy_quote?)
        @quote_changed = true
      end

      @status.preload_quote(quote)
      @quote = quote
      @quote_approval_uri = approval_uri

      quote.save
    elsif @status.quote.present?
      @quote = nil
      @status.quote.destroy
      @status.preload_quote(nil)
      @quote_changed = true
    end
  end

  def fetch_and_verify_quote!(quote, approval_uri, quote_uri)
    embedded_quote = safe_prefetched_embed(@account, @status_parser.quoted_object, @activity_json['@context'])
    ActivityPub::VerifyQuoteService.new.call(quote, approval_uri, fetchable_quoted_uri: quote_uri, prefetched_quoted_object: embedded_quote, request_id: @request_id)
  rescue Mastodon::UnexpectedResponseError, *Mastodon::HTTP_CONNECTION_ERRORS
    ActivityPub::RefetchAndVerifyQuoteWorker.perform_in(rand(PROCESSING_DELAY), quote.id, quote_uri, { 'request_id' => @request_id, 'approval_uri' => approval_uri })
  end

  def update_counts!
    likes = @status_parser.favourites_count
    shares = @status_parser.reblogs_count

    return if likes.nil? && shares.nil?

    status_stat = @status.status_stat || StatusStat.new(status_id: @status.id)
    status_stat.untrusted_reblogs_count = shares unless shares.nil?
    status_stat.untrusted_favourites_count = likes unless likes.nil?
    status_stat.save!
    @status.preload_status_stat(status_stat)
  end

  def expected_type?
    equals_or_includes_any?(@json['type'], ActivityPub::Activity::SUPPORTED_TYPES) || equals_or_includes_any?(@json['type'], ActivityPub::Activity::CONVERTED_TYPES)
  end

  def record_previous_edit!
    @previous_edit = @status.build_snapshot(at_time: @status.created_at, rate_limit: false) if @status.edits.empty?
  end

  def create_edits!
    return unless significant_changes?

    @previous_edit&.save!
    @status.snapshot!(account_id: @account.id, rate_limit: false)
  end

  def skip_download?
    return @skip_download if defined?(@skip_download)

    @skip_download ||= DomainBlock.reject_media?(@account.domain)
  end

  def unsupported_media_type?(mime_type)
    mime_type.present? && !MediaAttachment.supported_mime_types.include?(mime_type)
  end

  def significant_changes?
    @significant_changes
  end

  def text_significantly_changed?(previous_text, current_text)
    return false if previous_text == current_text

    HtmlAwareFormatter.new(previous_text.to_s, false).to_s != HtmlAwareFormatter.new(current_text.to_s, false).to_s
  end

  def spoiler_text_changed?(previous_spoiler_text, current_spoiler_text)
    previous_spoiler_text.to_s != current_spoiler_text.to_s
  end

  def already_updated_more_recently?
    @status.edited_at.present? && @status_parser.edited_at.present? && @status.edited_at > @status_parser.edited_at
  end

  def reset_preview_card!
    @status.reset_preview_card!
    LinkCrawlWorker.perform_in(rand(CRAWL_DELAY), @status.id, @next_links.first)
  end

  def broadcast_updates!
    ::DistributionWorker.perform_async(@status.id, { 'update' => true })
  end

  def queue_poll_notifications!
    poll = @status.preloadable_poll

    # If the poll had no expiration date set but now has, or now has a sooner
    # expiration date, and people have voted, schedule a notification

    return unless poll.present? && poll.expires_at.present? && poll.votes_exist?

    # If the poll had previously expired, notifications should have already been sent out (or scheduled),
    # and re-scheduling them would cause duplicate notifications for people who had already dismissed them
    # (see #37948)
    return if @previous_expires_at&.past?

    PollExpirationNotifyWorker.remove_from_scheduled(poll.id) if @previous_expires_at.present? && @previous_expires_at > poll.expires_at
    PollExpirationNotifyWorker.perform_at(poll.expires_at + 5.minutes, poll.id)
  end

  def forward_activity!
    return if @forwardable_json.blank?

    forwarder = ActivityPub::Forwarder.new(@account, @forwardable_json, @status)
    return unless forwarder.forwardable?

    forwarder.forward!
  end
end
