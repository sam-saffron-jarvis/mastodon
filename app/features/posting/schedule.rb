# frozen_string_literal: true

module Posting::Schedule
  module_function

  def create(account, status_attributes, scheduled_at:, options:)
    quoted_status = options[:quoted_status]
    draft = Status.new(status_attributes, account:)
    yield draft if block_given?
    Quotes::Draft.attach(draft, quoted_status) if quoted_status
    Antispam.new(draft).local_preflight_check!
    validate_draft!(draft)

    draft.delete # This validation draft must never be persisted with the uploads.
    NativeScheduledStatus.create!(account_id: account.id, scheduled_at:, params: publication_options(options), media_attachments: status_attributes.fetch(:media_attachments, []))
  rescue Antispam::SilentlyDrop
    NativeScheduledStatus.unsaved(account_id: account.id, scheduled_at:, params: publication_options(options), media_attachments: status_attributes.fetch(:media_attachments, []))
  end

  def validate_draft!(draft)
    draft.valid?
    poll = draft.preloadable_poll
    if poll && !poll.valid?
      poll.errors.each do |error|
        draft.errors.import(error, attribute: :"poll.#{error.attribute}")
      end
    end
    raise Mastodon::Persistence::RecordInvalid, draft if draft.errors.any?
  end
  private_class_method :validate_draft!

  def publication_options(options)
    options.except(:native_plain_commit, :native_poll_commit, :native_plain_schedule, :native_keyed_create, :native_photo_commit).tap do |attributes|
      attributes[:in_reply_to_id] = attributes.delete(:thread)&.id
      attributes[:application_id] = attributes.delete(:application)&.id
      attributes[:quoted_status_id] = attributes.delete(:quoted_status)&.id
      attributes[:scheduled_at] = nil
      attributes[:idempotency] = nil
      attributes[:with_rate_limit] = false
    end
  end
  private_class_method :publication_options
end
