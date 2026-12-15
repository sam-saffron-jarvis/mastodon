# frozen_string_literal: true

class UpdateStatusService < BaseService
  include Redisable
  include LanguagesHelper

  class NoChangesSubmittedError < StandardError; end

  def call(status, account_id, options = {})
    @status                    = status
    @options                   = options.dup
    @account_id                = account_id
    @media_attachments_changed = false
    @poll_changed              = false
    @previous_expires_at       = nil

    Status.write do |db, transaction|
      @status.lock_for_edit!(db)
      create_previous_edit!
      update_media_attachments!(db) if @options.key?(:media_ids)
      update_poll! if @options.key?(:poll)
      update_immediate_attributes!
      create_edit!

      previous_expires_at = @previous_expires_at
      recrawl = @status.text_previously_changed?
      transaction.after_commit { publish_edit(status, previous_expires_at:, recrawl:) }
    end

    @status
  rescue NoChangesSubmittedError
    @status.reload
  end

  private

  def update_media_attachments!(db)
    previous_media_attachments = @status.ordered_media_attachments.to_a
    next_media_attachments     = validate_media!(db)
    added_media_attachments    = next_media_attachments.reject { |media| previous_media_attachments.any? { |prev| prev.id == media.id } }

    (@options[:media_attributes] || []).each do |attributes|
      media = next_media_attachments.find { |attachment| attachment.id == attributes[:id].to_i }
      next if media.nil?

      media.update!(attributes.slice(:thumbnail, :description, :focus))
      @media_attachments_changed ||= media.significantly_changed?
    end

    MediaAttachment.attach_to_status(added_media_attachments.map(&:id), @status.id) if added_media_attachments.any?

    @status.ordered_media_attachment_ids = (@options[:media_ids] || []).map(&:to_i) & next_media_attachments.map(&:id)
    @media_attachments_changed ||= previous_media_attachments.map(&:id) != @status.ordered_media_attachment_ids
    @status.reset_media_attachments
    @status.preload_media_attachments(next_media_attachments)
    next_media_attachments.each { |media| media.status_id = @status.id; media.preload_status(@status) if media.respond_to?(:preload_status) }
  end

  def validate_media!(db)
    return [] if @options[:media_ids].blank? || !@options[:media_ids].is_a?(Enumerable)

    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.too_many') if @options[:media_ids].size > Status::MEDIA_ATTACHMENTS_LIMIT

    rows = StatusGraphQueries::AccountMediaForUpdate.variant(:lock).call(
      db, account_id: @status.account_id, status_id: @status.id,
      ids: @options[:media_ids].take(Status::MEDIA_ATTACHMENTS_LIMIT).map(&:to_i)
    )
    media_attachments = rows.map { |row| MediaAttachment.instantiate(row.to_h).preload_account(@status.account) }

    not_found_ids = @options[:media_ids].map(&:to_i) - media_attachments.map(&:id)
    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.not_found', ids: not_found_ids.join(', ')) if not_found_ids.any?

    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.images_and_video') if media_attachments.size > 1 && media_attachments.find(&:audio_or_video?)
    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.not_ready') if media_attachments.any? { |attachment| attachment.status_id.nil? && attachment.not_processed? }
    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.not_ready') if media_attachments.any?(&:not_processed?)

    media_attachments
  end

  def update_poll!
    previous_poll        = @status.preloadable_poll
    @previous_expires_at = previous_poll&.expires_at

    if @options[:poll].present?
      poll = previous_poll || Poll.new(account: @status.account, status: @status, votes_count: 0)

      @poll_changed = true if @options[:poll][:options] != poll.options || ActiveModel::Type::Boolean.new.cast(@options[:poll][:multiple]) != poll.multiple

      poll.options     = @options[:poll][:options]
      poll.hide_totals = @options[:poll][:hide_totals] || false
      poll.multiple    = @options[:poll][:multiple] || false
      poll.expires_in  = @options[:poll][:expires_in]
      poll.reset_votes! if @poll_changed
      poll.account_id ||= @status.account_id
      poll.status_id = @status.id
      poll.save!

      @status.preload_poll(poll)
      @status.poll_id = poll.id
    elsif previous_poll.present?
      previous_poll.destroy
      @poll_changed = true
      @status.preload_poll(nil)
      @status.poll_id = nil
    end

    @poll_changed = true if @previous_expires_at != @status.preloadable_poll&.expires_at
  end

  def update_immediate_attributes!
    if @options.key?(:text)
      @status.text = @options[:text].presence || ''
      @status.text = @options.delete(:spoiler_text) || '' if @status.text.blank? && @status.quote.blank?
    end
    @status.spoiler_text = @options[:spoiler_text] || '' if @options.key?(:spoiler_text)
    @status.sensitive    = @options[:sensitive] || @options[:spoiler_text].present? if @options.key?(:sensitive) || @options.key?(:spoiler_text)
    @status.language     = valid_locale_cascade(@options[:language], @status.language, @status.account.user&.settings&.[]('default_language'), @status.account.user&.locale, I18n.locale, I18n.default_locale)
    @status.quote_approval_policy = @options[:quote_approval_policy] if @options[:quote_approval_policy].present?

    raise NoChangesSubmittedError unless significant_changes?

    @status.edited_at = Time.now.utc
    @status.save!
  end

  def publish_edit(status, previous_expires_at:, recrawl:)
    queue_poll_notifications(status.preloadable_poll, previous_expires_at)
    if recrawl
      status.reset_preview_card!
      LinkCrawlWorker.perform_async(status.id)
    end

    ProcessHashtagsService.new.call(status)
    ProcessMentionsService.new.call(status)
    ProcessLinksService.new.call(status)
    DistributionWorker.perform_async(status.id, { 'update' => true })
    ActivityPub::StatusUpdateDistributionWorker.perform_async(status.id)
  end

  def queue_poll_notifications(poll, previous_expires_at)
    return if poll&.expires_at.nil?

    PollExpirationNotifyWorker.remove_from_scheduled(poll.id) if previous_expires_at && previous_expires_at > poll.expires_at
    PollExpirationNotifyWorker.perform_at(poll.expires_at + 5.minutes, poll.id)
  end

  def create_previous_edit!
    return if @status.edits.any?

    @status.snapshot!(at_time: @status.created_at, rate_limit: false)
  end

  def create_edit!
    @status.snapshot!(account_id: @account_id)
  end

  def significant_changes?
    @status.changed? || @poll_changed || @media_attachments_changed
  end
end
