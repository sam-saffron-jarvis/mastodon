# frozen_string_literal: true

module Posting::Edit
  extend LanguagesHelper

  class NoChangesSubmitted < StandardError; end
  private_constant :NoChangesSubmitted

  def self.call(status, editor_id:, options:)
    Status.write do |db, transaction|
      status.lock_for_edit!(db)
      unless Posting::History.exists?(status)
        Posting::History.record!(status, at_time: status.created_at, rate_limit: false)
      end
      media_changed = options.key?(:media_ids) && Posting::EditMedia.call(db, status, ids: options[:media_ids], attributes: options[:media_attributes])
      poll = Posting::EditPoll.call(status, options[:poll]) if options.key?(:poll)
      assign_attributes(status, options)
      raise NoChangesSubmitted unless status.changed? || poll&.changed || media_changed

      status.edited_at = Time.now.utc
      status.save!
      Posting::History.record!(status, account_id: editor_id)
      recrawl = status.text_previously_changed?
      transaction.after_commit { publish(status, previous_expires_at: poll&.previous_expires_at, recrawl:) }
    end
    status
  rescue NoChangesSubmitted
    status.reload
  end

  def self.assign_attributes(status, options)
    spoiler_text = options[:spoiler_text]
    spoiler_submitted = options.key?(:spoiler_text)
    if options.key?(:text)
      status.text = options[:text].presence || ''
      if status.text.blank? && status.quote.blank?
        status.text = spoiler_text || ''
        spoiler_text = nil
        spoiler_submitted = false
      end
    end
    status.spoiler_text = spoiler_text || '' if spoiler_submitted
    status.sensitive = options[:sensitive] || spoiler_text.present? if options.key?(:sensitive) || spoiler_submitted
    status.language = valid_locale_cascade(options[:language], status.language, status.account.user&.settings&.[]('default_language'), status.account.user&.locale, I18n.locale, I18n.default_locale)
    status.quote_approval_policy = options[:quote_approval_policy] if options[:quote_approval_policy].present?
  end
  private_class_method :assign_attributes

  def self.publish(status, previous_expires_at:, recrawl:)
    poll = status.preloadable_poll
    if poll&.expires_at
      PollExpirationNotifyWorker.remove_from_scheduled(poll.id) if previous_expires_at && previous_expires_at > poll.expires_at
      PollExpirationNotifyWorker.perform_at(poll.expires_at + 5.minutes, poll.id)
    end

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
  private_class_method :publish
end
